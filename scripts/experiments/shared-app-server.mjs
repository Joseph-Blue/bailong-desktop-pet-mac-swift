// 用法：node scripts/experiments/shared-app-server.mjs [--desktop]（Node 22+，macOS）
// 两个协议客户端共用桌面端随附 app-server。模型响应由本机 HTTP 服务提供。
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, mkdir, readdir, readFile, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';

const desktopMode = process.argv[2] === '--desktop';
if (process.argv.length !== (desktopMode ? 3 : 2)) throw new Error('参数： [--desktop]');
const cli = '/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex';
const work = await mkdtemp(join(tmpdir(), 'bailong-shared-server-'));
const config = join(work, 'codex');
const env = { HOME: work, CODEX_HOME: config, PATH: '/usr/bin:/bin:/usr/sbin:/sbin',
    HTTP_PROXY: 'http://127.0.0.1:1', HTTPS_PROXY: 'http://127.0.0.1:1', NO_PROXY: 'localhost,127.0.0.1' };
const marker = 'bailong-steer-fixture';
const firstRequest = Promise.withResolvers();
const releaseResponse = Promise.withResolvers();
let requestCount = 0;
let markerSeen = false;

async function timed(promise, label, ms = 12_000) {
    let timer;
    try {
        return await Promise.race([promise, new Promise((_, reject) => {
            timer = setTimeout(() => reject(new Error('超时：' + label)), ms);
        })]);
    } finally {
        clearTimeout(timer);
    }
}

// 第一条模型请求等待第二个客户端提交插话，避免用 sleep 猜测轮次进度。
const fixture = createServer(async (req, res) => {
    if (req.method !== 'POST' || req.url !== '/v1/responses') {
        res.writeHead(404).end();
        return;
    }
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const { input } = JSON.parse(Buffer.concat(chunks));
    const sequence = ++requestCount;
    const containsMarker = input.some(item => item.role === 'user' &&
        item.content?.some(part => part.text === marker));
    markerSeen ||= containsMarker;
    if (sequence === 1) {
        firstRequest.resolve();
        await releaseResponse.promise;
    }
    const item = { type: 'message', id: 'msg_' + sequence, role: 'assistant', status: 'completed',
        content: [{ type: 'output_text', text: containsMarker ? 'steer received' : 'fixture response' }] };
    const response = { id: 'resp_' + sequence, object: 'response' };
    const events = [
        { type: 'response.created', response },
        { type: 'response.output_item.added', output_index: 0, item },
        { type: 'response.output_item.done', output_index: 0, item },
        { type: 'response.completed', response: { ...response, status: 'completed', output: [item],
            usage: { input_tokens: 10, output_tokens: 2, total_tokens: 12 } } },
    ];
    res.writeHead(200, { 'Content-Type': 'text/event-stream' });
    res.end(events.map(event => 'event: ' + event.type + '\ndata: ' + JSON.stringify(event) + '\n\n').join(''));
});

async function connect(url, name) {
    const ws = new WebSocket(url);
    await timed(once(ws, 'open'), name + ' 握手');
    const pending = new Map();
    const completed = Promise.withResolvers();
    const started = [];
    let nextId = 0;
    ws.addEventListener('message', ({ data }) => {
        const frame = JSON.parse(data);
        if (frame.method === 'turn/started') started.push(frame.params);
        if (frame.method === 'turn/completed') completed.resolve(frame.params);
        const request = pending.get(frame.id);
        if (!request) return;
        pending.delete(frame.id);
        if (frame.error) request.reject(new Error(request.method + ': ' + frame.error.message));
        else request.resolve(frame.result);
    });
    ws.addEventListener('close', () => {
        for (const request of pending.values()) request.reject(new Error(name + ' 连接关闭'));
        pending.clear();
    });
    const call = (method, params) => {
        const id = ++nextId;
        const request = Promise.withResolvers();
        pending.set(id, { ...request, method });
        ws.send(JSON.stringify({ id, method, params }));
        return timed(request.promise, method);
    };
    await call('initialize', { clientInfo: { name, version: '1' }, capabilities: { experimentalApi: true } });
    ws.send(JSON.stringify({ method: 'initialized' }));
    return { ws, call, started, completed: completed.promise };
}

// 仅回收本脚本创建的子进程，避免影响同机正在运行的桌面端。
async function stop(child) {
    if (!child?.pid || child.exitCode !== null || child.signalCode !== null) return;
    const exited = once(child, 'exit');
    child.kill('SIGTERM');
    try {
        await timed(exited, '子进程退出', 4000);
    } catch {
        child.kill('SIGKILL');
        await exited;
    }
}

let server, desktop;
const clients = [];
async function startServer() {
    server = spawn(cli, ['app-server', '--listen', 'ws://127.0.0.1:0'], {
        cwd: work, env, stdio: ['ignore', 'ignore', 'pipe'],
    });
    const address = Promise.withResolvers();
    createInterface({ input: server.stderr }).on('line', line => {
        const match = line.match(/listening on:\s+(ws:\/\/127\.0\.0\.1:\d+)/);
        if (match) address.resolve(match[1]);
    });
    return timed(Promise.race([address.promise, once(server, 'exit').then(([code]) => {
        throw new Error('app-server 启动时退出：' + code);
    })]), 'app-server 监听');
}

function desktopConnected(port) {
    try {
        // 当前 Desktop 的 WebSocket 由直属 helper 持有，lsof 的 R 字段是父 PID。
        const result = execFileSync('/usr/sbin/lsof', ['-nP', '-R', '-iTCP:' + port,
            '-sTCP:ESTABLISHED', '-FpRn'], { encoding: 'utf8' });
        return result.split(/(?=^p\d+$)/m).some(record => {
            const fields = record.split('\n');
            return (fields.includes('p' + desktop.pid) || fields.includes('R' + desktop.pid)) &&
                fields.some(field => field.endsWith('->127.0.0.1:' + port));
        });
    } catch (error) {
        if (error.status === 1) return false;
        throw error;
    }
}

async function checkDesktop(threadId) {
    for (const client of clients) client.ws.close();
    await stop(server);
    const url = await startServer();
    const observer = await connect(url, 'bailong_desktop_observer');
    clients.push(observer);
    assert(!(await observer.call('thread/loaded/list', {})).data.includes(threadId));
    const profile = join(work, 'electron');
    desktop = spawn('/Applications/ChatGPT.app/Contents/MacOS/ChatGPT', [
        '--user-data-dir=' + profile, '--use-mock-keychain', '--disable-background-networking',
        '--proxy-server=http://127.0.0.1:1', 'codex://threads/' + threadId,
    ], { cwd: work, env: { ...env, CODEX_ELECTRON_USER_DATA_PATH: profile, CODEX_APP_SERVER_WS_URL: url },
        stdio: 'ignore' });
    await once(desktop, 'spawn');
    console.log('实验目录 %s，Desktop PID %d，app-server PID %d，回环端口 %s', work, desktop.pid, server.pid, new URL(url).port);
    let connected = false, loaded = false;
    const deadline = Date.now() + 25_000;
    while (Date.now() < deadline) {
        if (desktop.exitCode !== null || desktop.signalCode !== null) throw new Error('实验桌面端已退出');
        if (!connected && desktopConnected(new URL(url).port)) {
            connected = true;
            console.log('PASS 隔离 Desktop 或其直属 helper 已建立到实验端口的 TCP 连接');
        }
        if ((await observer.call('thread/loaded/list', {})).data.includes(threadId)) {
            loaded = true;
            break;
        }
        await delay(1000);
    }
    assert(connected || desktopConnected(new URL(url).port), '未观测到 Desktop 连入实验端口');
    // 只核对临时配置的桌面日志。durable 是另一台主机，其连接结果与 local 无关。
    const logDir = join(work, 'Library/Logs/com.openai.codex');
    const paths = (await readdir(logDir, { recursive: true })).filter(path => path.endsWith('.log'));
    const lines = (await Promise.all(paths.map(path => readFile(join(logDir, path), 'utf8')))).join('\n').split('\n');
    assert(lines.some(line => ['hostId=local ', 'initialized=true ', 'next=connected ', 'transport=websocket']
        .every(key => line.includes(key))), '未确认 Desktop 本地协议握手');
    assert(lines.some(line => ['conversationId=' + threadId + ' ', 'method=thread/read ', 'errorCode=null ']
        .every(key => line.includes(key))), '未确认 Desktop 成功读取指定会话');
    console.log('PASS Desktop 在 local 主机完成 WebSocket 初始化，并成功读取目标会话 UUID');
    const { thread } = await observer.call('thread/read', { threadId });
    console.log('服务重启后观察到会话已加载：%s；最终协议状态：%s', loaded, thread.status.type);
}

try {
    await mkdir(config);
    fixture.listen(0, '127.0.0.1');
    await once(fixture, 'listening');
    await writeFile(join(config, 'config.toml'), [
        'model = "gpt-5.4"', 'model_provider = "fixture"', 'approval_policy = "never"',
        'sandbox_mode = "read-only"', 'cli_auth_credentials_store = "file"',
        '[model_providers.fixture]', 'name = "Local fixture"', 'wire_api = "responses"',
        'requires_openai_auth = false', 'request_max_retries = 0', 'stream_max_retries = 0',
        'base_url = "http://127.0.0.1:' + fixture.address().port + '/v1"',
        '[features]', 'daemon_auto_start = false', '[analytics]', 'enabled = false', '',
    ].join('\n'));
    const url = await startServer();
    const owner = await connect(url, 'bailong_fixture_owner');
    clients.push(owner);
    const { thread } = await owner.call('thread/start', { cwd: work, modelProvider: 'fixture',
        model: 'gpt-5.4', approvalPolicy: 'never', sandbox: 'read-only' });
    const pet = await connect(url, 'bailong_fixture_pet');
    clients.push(pet);
    const loaded = await pet.call('thread/loaded/list', {});
    assert(loaded.data.includes(thread.id), '第二个客户端未看到原会话');
    console.log('PASS 第二个连接发现首个连接已加载的会话');
    const { turn } = await owner.call('turn/start', { threadId: thread.id, input: [{ type: 'text', text: 'fixture start' }] });
    await timed(firstRequest.promise, '本机模拟服务收到首条请求');
    const receipt = await pet.call('turn/steer', { threadId: thread.id, expectedTurnId: turn.id,
        input: [{ type: 'text', text: marker }] });
    assert.equal(receipt.turnId, turn.id);
    console.log('PASS 第二个连接收到与原轮次 ID 相同的插话回执');
    releaseResponse.resolve();
    const end = await timed(owner.completed, '原客户端收到轮次终态');
    assert.equal(end.threadId, thread.id);
    assert.equal(end.turn.id, turn.id);
    assert.equal(end.turn.status, 'completed', JSON.stringify(end.turn.error));
    assert.deepEqual(owner.started.map(p => p.turn.id), [turn.id]);
    assert(markerSeen, '本机模拟服务未在用户输入中收到插话');
    console.log('PASS 本机模拟服务读到插话，原连接收到同一轮 completed，全程只启动一轮');
    if (desktopMode) await checkDesktop(thread.id);
} finally {
    releaseResponse.resolve();
    for (const client of clients) client.ws.close();
    await stop(desktop);
    await stop(server);
    fixture.closeAllConnections();
    fixture.close();
    await rm(work, { recursive: true, force: true });
}
