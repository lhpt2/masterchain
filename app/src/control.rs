//! The connection between the background service and its windows / the command line: a Unix
//! socket in the runtime directory. Each message is text ending in a NUL byte; a request is a
//! command line ("scene Live", "rack 3/4", "state" …), the answer starts with "ok" or "error".

use std::io::{BufRead, BufReader, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::{Duration, Instant};

pub fn socket_path() -> PathBuf {
    let dir = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from).unwrap_or_else(std::env::temp_dir);
    let user = std::env::var("USER").unwrap_or_default();
    dir.join(if user.is_empty() { "masterchain.sock".to_string() } else { format!("masterchain-{user}.sock") })
}

pub fn write_message(stream: &mut impl Write, text: &str) -> std::io::Result<()> {
    stream.write_all(text.as_bytes())?;
    stream.write_all(&[0])?;
    stream.flush()
}

pub fn read_message(reader: &mut impl BufRead) -> std::io::Result<Option<String>> {
    let mut buffer = Vec::new();
    if reader.read_until(0, &mut buffer)? == 0 {
        return Ok(None);
    }
    if buffer.last() == Some(&0) {
        buffer.pop();
    }
    Ok(Some(String::from_utf8_lossy(&buffer).into_owned()))
}

/// A connection to the running service.
pub struct Client {
    reader: BufReader<UnixStream>,
}

impl Client {
    pub fn connect() -> std::io::Result<Self> {
        let stream = UnixStream::connect(socket_path())?;
        stream.set_read_timeout(Some(Duration::from_secs(10)))?;
        Ok(Self { reader: BufReader::new(stream) })
    }

    /// Connects to the service, starting it in the background first if it isn't running.
    pub fn connect_or_start() -> Result<Self, String> {
        if let Ok(client) = Self::connect() {
            return Ok(client);
        }
        let exe = std::env::current_exe().map_err(|e| e.to_string())?;
        use std::os::unix::process::CommandExt;
        std::process::Command::new(exe)
            .arg("daemon")
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::null())
            .stderr(std::process::Stdio::null())
            .process_group(0) // survives the terminal it was started from
            .spawn()
            .map_err(|e| format!("The background service couldn't be started: {e}"))?;
        let deadline = Instant::now() + Duration::from_secs(5);
        loop {
            match Self::connect() {
                Ok(client) => return Ok(client),
                Err(_) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(50)),
                Err(e) => return Err(format!("The background service doesn't answer: {e}")),
            }
        }
    }

    /// Sends a command; `Ok` with the answer after "ok", `Err` with the message after "error".
    pub fn request(&mut self, command: &str) -> Result<String, String> {
        write_message(self.reader.get_mut(), command).map_err(|e| e.to_string())?;
        let answer = read_message(&mut self.reader).map_err(|e| e.to_string())?.ok_or("The service has quit.")?;
        match answer.split_once(' ').unwrap_or((&answer, "")) {
            ("ok", rest) => Ok(rest.to_string()),
            (_, rest) => Err(rest.to_string()),
        }
    }
}
