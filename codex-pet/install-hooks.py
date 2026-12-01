#!/usr/bin/env python3
"""把本机 Rust core 的 Hook 登记到指定 Codex 项目。"""
import argparse
import json
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import threading


def project_layers(project):
    for parent in (project, *project.parents):
        if (parent / ".git").exists():
            listing = subprocess.check_output(["git", "-C", parent, "worktree", "list", "--porcelain", "-z"])
            records = [row.split(b"\0") for row in listing.split(b"\0\0") if row]
            if b"bare" not in records[0]:
                folders = [Path(os.fsdecode(row[0].removeprefix(b"worktree "))) / project.relative_to(parent)
                           for row in records]
                return [folder / ".codex" for i, folder in enumerate(folders) if i == 0 or folder.is_dir()]
            break
    return [project / ".codex"]


def merge_hooks(config, generated):
    hooks = config.setdefault("hooks", {})
    changed = []
    for event, wanted_groups in generated["hooks"].items():
        groups = hooks.setdefault(event, [])
        if not isinstance(groups, list):
            raise ValueError(f"{event} 的配置需要事件组列表")
        for wanted in wanted_groups:
            missing = []
            for handler in wanted["hooks"]:
                present = False
                for group in groups:
                    if not isinstance(group, dict) or not isinstance(group.get("hooks"), list):
                        raise ValueError(f"{event} 的事件组缺少 hooks 列表")
                    for entry in group["hooks"]:
                        if entry.get("type") != "command" or entry.get("command") != handler["command"]:
                            continue
                        if group.get("matcher") != wanted.get("matcher"):
                            raise ValueError(f"{event} 已为同一个 core 配置了其他 matcher，请核对该事件组")
                        if present:
                            raise ValueError(f"{event} 已重复登记同一条 core 命令，请核对该事件组")
                        present = True
                        if entry.get("timeout") != handler["timeout"]:
                            entry["timeout"] = handler["timeout"]
                            if event not in changed:
                                changed.append(event)
                if not present:
                    missing.append(handler)
            if missing:
                groups.append({**wanted, "hooks": missing})
                if event not in changed:
                    changed.append(event)
    return changed


def write_hooks(target, generated):
    lock = target.with_suffix(".json.lock")
    try:
        staged = lock.open("xb")
    except FileExistsError:
        raise ValueError(f"配置锁已存在：{lock}") from None
    renamed = False
    try:
        with staged:
            original = target.read_bytes() if target.exists() else None
            config = json.loads(original) if original is not None else {}
            if not isinstance(config, dict) or not isinstance(config.get("hooks", {}), dict):
                raise ValueError(f"{target} 顶层和 hooks 字段需要 JSON 对象")
            changed = merge_hooks(config, generated)
            if not changed:
                return changed
            lock.chmod(stat.S_IMODE(target.stat().st_mode) if original is not None else 0o600)
            staged.write((json.dumps(config, ensure_ascii=False, indent=2) + "\n").encode())
        if original is None:
            os.link(lock, target)
        else:
            if target.read_bytes() != original:
                raise ValueError(f"登记期间配置已被修改，请重新运行：{target}")
            os.replace(lock, target)
            renamed = True
        return changed
    finally:
        if not renamed:
            lock.unlink(missing_ok=True)


def install(project, generated):
    layers = project_layers(project)
    target = layers[0] / "hooks.json"
    user_config = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex").resolve()
    for directory in layers:
        if directory.parent.resolve() == Path.home() or directory.resolve() == user_config:
            raise ValueError("请选择要登记 Hook 的项目目录")
        if directory.is_symlink():
            raise ValueError(f"项目配置目录是符号链接：{directory}")
    if target.is_symlink():
        raise ValueError(f"项目配置文件是符号链接：{target}")
    layers[0].mkdir(mode=0o700, parents=True, exist_ok=True)
    changed = write_hooks(target, generated)
    # Codex discovers the shared hooks only for worktrees with a .codex directory.
    for directory in layers[1:]:
        directory.mkdir(mode=0o700, exist_ok=True)
    return target, changed


def list_hooks(project):
    cli = os.environ.get("CODEX_PET_CLI") or "codex"
    with tempfile.TemporaryFile() as errors, subprocess.Popen(
        [cli, "app-server", "--listen", "stdio://"], cwd=project, text=True, encoding="utf-8",
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors,
    ) as process:
        timeout = threading.Timer(10, process.kill)
        timeout.start()
        def send(frame):
            process.stdin.write(json.dumps(frame) + "\n")
            process.stdin.flush()
        def request(i, method, params):
            send({"id": i, "method": method, "params": params})
            for line in process.stdout:
                response = json.loads(line)
                if response.get("id") == i and "method" not in response:
                    if "error" in response:
                        raise ValueError(response["error"]["message"])
                    return response["result"]
            errors.seek(0)
            detail = errors.read().decode(errors="replace").strip().splitlines()
            raise ValueError(detail[-1] if detail else "Codex 未返回 Hook 状态")
        try:
            request(1, "initialize", {"clientInfo": {"name":"codex_pet_hook_check","version":"1"},
                                      "capabilities": {"experimentalApi":True}})
            send({"method":"initialized"})
            entries = request(2, "hooks/list", {"cwds":[str(project)]})["data"]
            return next(entry for entry in entries if Path(entry["cwd"]).resolve() == project)
        except StopIteration:
            raise ValueError("Codex 未返回所选项目") from None
        finally:
            timeout.cancel()
            process.stdin.close()
            if process.poll() is None:
                process.terminate()


def hook_status(generated, entry):
    if entry["errors"]:
        raise ValueError("；".join(error["message"] for error in entry["errors"]))
    expected = generated["hooks"]
    issues = {}
    found = ready = 0
    for name, (group,) in expected.items():
        handler, = group["hooks"]
        event = name[0].lower() + name[1:]
        rows = [row for row in entry["hooks"] if row["eventName"] == event
                and row.get("command") == handler["command"] and row.get("handlerType") == "command"]
        if rows:
            found += 1
        if not rows:
            reason = "缺少"
        elif len(rows) > 1:
            reason = "重复登记"
        elif (rows[0].get("matcher") != group.get("matcher") or rows[0]["timeoutSec"] != handler["timeout"]
              or rows[0].get("async", False)):
            reason = "配置不符"
        elif not rows[0]["enabled"]:
            reason = "已停用"
        elif rows[0]["trustStatus"] not in ("trusted", "managed"):
            reason = "待信任"
        else:
            ready += 1
            continue
        issues.setdefault(reason, []).append(name)
    if not found:
        return "未发现桌宠 Hook，可选择「登记项目 Hook…」。"
    summary = f"已发现 {found}/{len(expected)}，就绪 {ready}/{len(expected)}"
    for reason, events in issues.items():
        summary += "；" + reason + (" " + str(len(events)) + " 项" if len(events) == len(expected)
                                  else " " + "、".join(events))
    if "待信任" in issues or "已停用" in issues:
        summary += "。请在该项目的 Codex 中打开 /hooks 核对，再重新检查。"
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, nargs="?", default=Path.cwd(), help="目标项目目录，默认当前目录")
    name = "codex-pet-core.exe" if os.name == "nt" else "codex-pet-core"
    default = Path(__file__).resolve().parent / "target" / "debug" / name
    parser.add_argument("--binary", type=Path, default=default, help="要登记的 Rust core 可执行文件")
    parser.add_argument("--check", action="store_true", help="仅查询 Codex 实际发现与信任的 Hook")
    args = parser.parse_args()
    try:
        project = args.project.resolve(strict=True)
        binary = args.binary.resolve()
        if not project.is_dir():
            raise ValueError("请选择项目目录")
        if not binary.is_file():
            raise ValueError(f"找不到 Rust core：{binary}")
        generated = json.loads(subprocess.check_output([binary, "hooks-config"]))
        if args.check:
            print(hook_status(generated, list_hooks(project)))
        else:
            target, changed = install(project, generated)
            print(f"{target}  " + ("已登记或更新 " + "、".join(changed) if changed else "已登记"))
    except (OSError, ValueError, KeyError, AttributeError, subprocess.CalledProcessError) as error:
        operation = "检查" if args.check else "登记"
        parser.exit(1, f"{operation}失败：{error}\n")
