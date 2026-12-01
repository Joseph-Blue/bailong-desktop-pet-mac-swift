use crate::{Result, read_frame, send, uuid};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    env, fs, io,
    net::{Ipv4Addr, SocketAddrV4, TcpListener, TcpStream},
    path::PathBuf,
    time::Duration,
};

fn directory() -> Result<PathBuf> {
    if let Some(p) = env::var_os("CODEX_PET_RUNTIME") {
        let path = PathBuf::from(p);
        if !path.is_absolute() {
            return Err("CODEX_PET_RUNTIME 需要绝对路径".into());
        }
        return Ok(path);
    }
    let root = if cfg!(windows) {
        "LOCALAPPDATA"
    } else {
        "HOME"
    };
    Ok(PathBuf::from(env::var_os(root).ok_or("找不到用户目录")?).join(".codex-pet"))
}

#[derive(Serialize, Deserialize)]
pub struct Endpoint {
    port: u16,
    client: String,
    server: String,
}

pub struct Listener {
    pub socket: TcpListener,
    endpoint: Endpoint,
    directory: PathBuf,
    _lock: fs::File,
}

impl Listener {
    pub fn bind() -> Result<Self> {
        let directory = directory()?;
        let mut builder = fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::{DirBuilderExt, MetadataExt};
            builder.mode(0o700);
            builder.recursive(true).create(&directory)?;
            let meta = fs::symlink_metadata(&directory)?;
            if !meta.is_dir() || meta.mode() & 0o077 != 0 {
                return Err("运行目录需要当前用户专用的 0700 目录".into());
            }
        }
        #[cfg(not(unix))]
        builder.recursive(true).create(&directory)?;
        let lock = fs::File::options()
            .create(true)
            .truncate(false)
            .read(true)
            .write(true)
            .open(directory.join("hub.lock"))?;
        lock.try_lock()
            .map_err(|e| format!("桌宠监听器已被占用：{e}"))?;
        let socket = TcpListener::bind((Ipv4Addr::LOCALHOST, 0))?;
        let endpoint = Endpoint {
            port: socket.local_addr()?.port(),
            client: uuid(),
            server: uuid(),
        };
        fs::write(
            directory.join("endpoint.json"),
            serde_json::to_vec(&endpoint)?,
        )?;
        Ok(Self {
            socket,
            endpoint,
            directory,
            _lock: lock,
        })
    }
    pub fn keys(&self) -> (String, String) {
        (self.endpoint.client.clone(), self.endpoint.server.clone())
    }
}
impl Drop for Listener {
    fn drop(&mut self) {
        let _ = fs::remove_file(self.directory.join("endpoint.json"));
    }
}

pub fn connect() -> Result<TcpStream> {
    let e: Endpoint = serde_json::from_slice(&fs::read(directory()?.join("endpoint.json"))?)?;
    let mut s = TcpStream::connect_timeout(
        &SocketAddrV4::new(Ipv4Addr::LOCALHOST, e.port).into(),
        Duration::from_secs(2),
    )?;
    timeouts(&s, 3)?;
    send(&mut s, &json!(e.client))?;
    if read_frame(&mut io::BufReader::new(&s))? != Some(json!(e.server)) {
        return Err("桌宠端点身份不匹配".into());
    }
    Ok(s)
}
pub fn timeouts(s: &TcpStream, seconds: u64) -> io::Result<()> {
    s.set_read_timeout(Some(Duration::from_secs(seconds)))?;
    s.set_write_timeout(Some(Duration::from_secs(3)))
}
pub fn exchange(s: &mut TcpStream, payload: &Value, seconds: u64) -> Result<Value> {
    timeouts(s, seconds)?;
    send(s, payload)?;
    read_frame(&mut io::BufReader::new(s))?.ok_or_else(|| "桌宠连接已关闭".into())
}
