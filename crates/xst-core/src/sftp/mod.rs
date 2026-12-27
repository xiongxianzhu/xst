//! SFTP v3 over an OpenSSH subsystem. Authentication and host keys are handled by OpenSSH.
mod cancel;
mod ffi;
mod login;
pub(crate) use login::Login;
mod resume;
pub(crate) use cancel::XSftpCancel;
use std::ffi::OsStr;
use std::fs::{self, File, OpenOptions};
use std::hash::{BuildHasher, RandomState};
use std::io::{self, Error, ErrorKind, Read, Write};
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::{Component, Path, PathBuf};
use std::process::{ChildStdin, ChildStdout, Command, Stdio};
use std::sync::mpsc::{self, Receiver};
use std::time::Duration;

const CHUNK: usize = 32 * 1024;
const MAX_PACKET: usize = 2 * 1024 * 1024;
const MAX_DEPTH: usize = 128;
// Packet types defined by the SSH file transfer protocol, version 3.
const OPEN: u8 = 3;
const CLOSE: u8 = 4;
const READ: u8 = 5;
const WRITE: u8 = 6;
const LSTAT: u8 = 7;
#[cfg(unix)]
const SETSTAT: u8 = 9;
#[cfg(unix)]
const FSETSTAT: u8 = 10;
const OPENDIR: u8 = 11;
const READDIR: u8 = 12;
const REMOVE: u8 = 13;
const MKDIR: u8 = 14;
const RMDIR: u8 = 15;
const REALPATH: u8 = 16;
const RENAME: u8 = 18;
const STATUS: u8 = 101;
const HANDLE: u8 = 102;
const DATA: u8 = 103;
const NAME: u8 = 104;
const ATTRS: u8 = 105;
const FILE: u8 = 1;
const DIR: u8 = 2;
const LINK: u8 = 3;

#[cfg(any(windows, test))]
fn proxy_option(proxy: &str) -> io::Result<String> {
    let bad = || invalid("Invalid SSH proxy");
    let (proxy, id) = match proxy.split_once('#') {
        Some((url, id))
            if id.len() == 36
                && id.bytes().enumerate().all(|(i, b)| {
                    if matches!(i, 8 | 13 | 18 | 23) {
                        b == b'-'
                    } else {
                        b.is_ascii_hexdigit()
                    }
                }) =>
        {
            (url, format!(" {id}"))
        }
        Some(_) => return Err(bad()),
        None => (proxy, String::new()),
    };
    let (scheme, endpoint) = proxy.split_once("://").ok_or_else(bad)?;
    let (name, port) = endpoint.rsplit_once(':').ok_or_else(bad)?;
    if !matches!(scheme, "http" | "https" | "socks5")
        || !port.bytes().all(|b| b.is_ascii_digit())
        || port.parse::<u16>().unwrap_or_default() == 0
        || name.is_empty()
        || name.starts_with('-')
        || name.len() > 253
        || !(name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-_".contains(&b))
            || name
                .strip_prefix('[')
                .and_then(|s| s.strip_suffix(']'))
                .is_some_and(|s| s.parse::<std::net::Ipv6Addr>().is_ok()))
    {
        return Err(bad());
    }
    let helper = std::env::current_exe()?.with_file_name("xst-proxy.exe");
    let path = helper
        .to_str()
        .ok_or_else(bad)?
        .replace('\\', "/")
        .replace('%', "%%");
    Ok(format!(r#"-oProxyCommand="{path}" {proxy} %h %p{id}"#))
}

pub(crate) fn ssh_command(
    host: &str,
    port: u16,
    identity: &str,
    control: &str,
    _password_ref: &str,
    proxy: &str,
) -> io::Result<Command> {
    let (user, addr) = host.split_once('@').unwrap_or(("", host));
    if addr.is_empty()
        || addr.starts_with('-')
        || host.starts_with(['-', '@'])
        || !addr
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-_:[]%".contains(&b))
        || !user
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-+".contains(&b))
    {
        return Err(invalid("Invalid SSH destination"));
    }
    #[cfg(windows)]
    let mut cmd = {
        use std::os::windows::process::CommandExt;
        let root =
            std::env::var_os("SystemRoot").ok_or_else(|| Error::other("Missing SystemRoot"))?;
        let mut c = Command::new(Path::new(&root).join("System32/OpenSSH/ssh.exe"));
        c.creation_flags(0x08000000);
        if !_password_ref.is_empty() {
            c.arg("-oPreferredAuthentications=password");
            if _password_ref != "prompt" {
                c.arg("-oNumberOfPasswordPrompts=1");
            }
        }
        c.env("XST_SSH_CREDENTIAL", _password_ref)
            .env("XST_SSH_PORT", port.to_string());
        c.env("SSH_ASKPASS", std::env::current_exe()?)
            .env("SSH_ASKPASS_REQUIRE", "force")
            .env("XST_SFTP_ASKPASS_HOST", host)
            .arg("-oBatchMode=no");
        c
    };
    #[cfg(not(windows))]
    let mut cmd = {
        let mut c = Command::new("/usr/bin/ssh");
        if control.is_empty() {
            #[cfg(target_os = "macos")]
            if let Some(helper) = std::env::current_exe()?
                .parent()
                .and_then(Path::parent)
                .map(|p| p.join("Helpers/xst-settings.app/Contents/MacOS/xst-settings"))
                .filter(|p| p.is_file())
            {
                c.env("SSH_ASKPASS", helper)
                    .env("SSH_ASKPASS_REQUIRE", "force")
                    .env_remove("XST_SSH_ACCOUNT")
                    .env("XST_SFTP_ASKPASS_HOST", host);
            } else {
                c.arg("-oBatchMode=yes");
            }
            #[cfg(not(target_os = "macos"))]
            c.arg("-oBatchMode=yes");
        } else {
            c.arg("-oBatchMode=yes");
        }
        c
    };
    if !proxy.is_empty() {
        #[cfg(windows)]
        cmd.arg(proxy_option(proxy)?).arg("-oControlPath=none");
        #[cfg(not(windows))]
        return Err(invalid("Use an SSH master for proxied SFTP"));
    }
    cmd.args([
        "-T",
        "-oStrictHostKeyChecking=yes",
        "-oClearAllForwardings=yes",
        "-oControlMaster=no",
        "-oRemoteCommand=none",
        "-oConnectTimeout=15",
        "-oServerAliveInterval=15",
        "-oServerAliveCountMax=2",
    ]);
    if port != 0 {
        cmd.arg("-p").arg(port.to_string());
    }
    if !identity.is_empty() {
        cmd.arg("-i").arg(identity);
    }
    if !control.is_empty() {
        cmd.arg("-S").arg(control);
        // A pane-owned transfer must use its authenticated master, even if
        // the alias changes or the socket disappears before the new channel opens.
        #[cfg(unix)]
        cmd.arg("-oProxyCommand=/usr/bin/false");
    }
    Ok(cmd)
}

fn invalid(reason: &str) -> Error {
    Error::new(ErrorKind::InvalidData, reason)
}

fn string(dst: &mut Vec<u8>, value: &[u8]) {
    dst.extend_from_slice(&(value.len() as u32).to_be_bytes());
    dst.extend_from_slice(value);
}

fn take<'a>(src: &mut &'a [u8], n: usize) -> io::Result<&'a [u8]> {
    let (value, rest) = src
        .split_at_checked(n)
        .ok_or_else(|| invalid("Truncated SFTP response"))?;
    *src = rest;
    Ok(value)
}
fn number(src: &mut &[u8]) -> io::Result<u32> {
    Ok(u32::from_be_bytes(take(src, 4)?.try_into().unwrap()))
}
fn bytes<'a>(src: &mut &'a [u8]) -> io::Result<&'a [u8]> {
    let n = number(src)? as usize;
    take(src, n)
}
fn text(src: &mut &[u8]) -> io::Result<String> {
    let value = str::from_utf8(bytes(src)?).map_err(|_| invalid("File name is not UTF-8"))?;
    if value.contains('\0') {
        return Err(invalid("Invalid NUL in SFTP name"));
    }
    Ok(value.to_owned())
}

#[derive(Default)]
struct Attributes {
    kind: u8,
    size: u64,
    has_size: bool,
    modified: Option<u32>,
    #[cfg(unix)]
    mode: u32,
}
fn attrs(src: &mut &[u8]) -> io::Result<Attributes> {
    let flags = number(src)?;
    let mut a = Attributes::default();
    if flags & 1 != 0 {
        a.has_size = true;
        a.size = u64::from_be_bytes(take(src, 8)?.try_into().unwrap());
    }
    if flags & 2 != 0 {
        take(src, 8)?;
    }
    if flags & 4 != 0 {
        let mode = number(src)?;
        #[cfg(unix)]
        {
            a.mode = mode & 0o777;
        }
        a.kind = match mode & 0o170000 {
            0o100000 => FILE,
            0o040000 => DIR,
            0o120000 => LINK,
            _ => 0,
        };
    }
    if flags & 8 != 0 {
        number(src)?;
        a.modified = Some(number(src)?);
    }
    if flags & 0x80000000 != 0 {
        for _ in 0..number(src)? {
            bytes(src)?;
            bytes(src)?;
        }
    }
    Ok(a)
}
fn local_name(name: &str) -> io::Result<&str> {
    if Path::new(name).components().collect::<Vec<_>>() != [Component::Normal(OsStr::new(name))] {
        return Err(invalid("Unsafe local file name"));
    }
    #[cfg(windows)]
    {
        let stem = name
            .split('.')
            .next()
            .unwrap_or("")
            .trim_end()
            .to_ascii_uppercase();
        if name.contains([':', '/', '\\', '<', '>', '"', '|', '?', '*'])
            || name.chars().any(char::is_control)
            || name.ends_with([' ', '.'])
            || matches!(
                stem.as_str(),
                "CON" | "PRN" | "AUX" | "NUL" | "CONIN$" | "CONOUT$"
            )
            || ["COM", "LPT"].iter().any(|p| {
                stem.strip_prefix(p).is_some_and(|s| {
                    s.len() == 1 && s.as_bytes()[0].is_ascii_digit() || matches!(s, "¹" | "²" | "³")
                })
            })
        {
            return Err(invalid("Unsupported Windows file name"));
        }
    }
    Ok(name)
}
fn join(dir: &str, name: &str) -> String {
    format!("{}/{}", dir.trim_end_matches('/'), name)
}
fn entry_path(path: &str) -> io::Result<()> {
    if path.is_empty() || path.ends_with('/') || path.split('/').any(|s| matches!(s, "." | "..")) {
        Err(invalid("Select a named file or directory"))
    } else {
        Ok(())
    }
}
fn depth_ok(depth: usize) -> io::Result<()> {
    if depth > MAX_DEPTH {
        Err(invalid("Directory nesting limit exceeded"))
    } else {
        Ok(())
    }
}

// SFTP v3 SSH_FILEXFER_ATTR_PERMISSIONS followed by ordinary access bits only.
fn mode_attrs(mode: u32) -> [u8; 8] {
    let mut attrs = [0, 0, 0, 4, 0, 0, 0, 0];
    attrs[4..].copy_from_slice(&(mode & 0o777).to_be_bytes());
    attrs
}

fn private_directory(path: &Path) -> io::Result<()> {
    #[cfg(unix)]
    {
        fs::DirBuilder::new().mode(0o700).create(path)
    }
    #[cfg(not(unix))]
    {
        fs::create_dir(path)
    }
}

// std::fs::rename can replace an existing file or empty directory. Both names
// are on the destination volume, so publishing needs only an exclusive rename.
#[cfg(any(target_os = "macos", target_os = "linux"))]
fn publish_exclusive(from: &Path, to: &Path) -> io::Result<()> {
    use std::ffi::{CString, c_char};
    use std::os::unix::ffi::OsStrExt;
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    #[cfg(target_os = "macos")]
    let result = {
        unsafe extern "C" {
            fn renamex_np(from: *const c_char, to: *const c_char, flags: u32) -> i32;
        }
        const RENAME_EXCL: u32 = 0x4;
        unsafe { renamex_np(from.as_ptr(), to.as_ptr(), RENAME_EXCL) }
    };
    #[cfg(target_os = "linux")]
    let result = {
        unsafe extern "C" {
            fn renameat2(
                olddir: i32,
                from: *const c_char,
                newdir: i32,
                to: *const c_char,
                flags: u32,
            ) -> i32;
        }
        const AT_FDCWD: i32 = -100;
        const RENAME_NOREPLACE: u32 = 1;
        unsafe {
            renameat2(
                AT_FDCWD,
                from.as_ptr(),
                AT_FDCWD,
                to.as_ptr(),
                RENAME_NOREPLACE,
            )
        }
    };
    if result == 0 {
        Ok(())
    } else {
        Err(Error::last_os_error())
    }
}
#[cfg(windows)]
fn publish_exclusive(from: &Path, to: &Path) -> io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    #[link(name = "kernel32")]
    unsafe extern "system" {
        fn MoveFileW(from: *const u16, to: *const u16) -> i32;
    }
    let from: Vec<_> = from.as_os_str().encode_wide().chain([0]).collect();
    let to: Vec<_> = to.as_os_str().encode_wide().chain([0]).collect();
    if unsafe { MoveFileW(from.as_ptr(), to.as_ptr()) } != 0 {
        Ok(())
    } else {
        Err(Error::last_os_error())
    }
}
#[cfg(not(any(target_os = "macos", target_os = "linux", windows)))]
fn publish_exclusive(_: &Path, _: &Path) -> io::Result<()> {
    Err(Error::new(
        ErrorKind::Unsupported,
        "Exclusive rename is unavailable",
    ))
}

fn download_target(local: &Path) -> io::Result<PathBuf> {
    let name = local
        .file_name()
        .ok_or_else(|| invalid("Missing local destination name"))?;
    let parent = local
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    // On Windows canonicalize also supplies the extended-length absolute path
    // expected by the native move operation.
    let parent = parent.canonicalize()?;
    let target = parent.join(name);
    match fs::symlink_metadata(&target) {
        Ok(_) => {
            return Err(Error::new(
                ErrorKind::AlreadyExists,
                format!("Destination already exists: {}", target.display()),
            ));
        }
        Err(e) if e.kind() == ErrorKind::NotFound => {}
        Err(e) => return Err(e),
    }
    Ok(target)
}

fn stage_download(
    local: &Path,
    transfer: impl FnOnce(&Path, &mut Vec<(PathBuf, bool)>) -> io::Result<()>,
) -> io::Result<()> {
    let target = download_target(local)?;
    let parent = target.parent().unwrap();
    let token = RandomState::new().hash_one(&target);
    let staging = parent.join(format!(".xst-download-{token:016x}"));
    private_directory(&staging)?;
    let payload = staging.join("payload");
    let mut created = Vec::new();
    let result =
        transfer(&payload, &mut created).and_then(|()| publish_exclusive(&payload, &target));
    if result.is_err() {
        // A completed subtree may already have its read-only final mode.
        #[cfg(unix)]
        for (path, is_dir) in &created {
            if *is_dir && fs::symlink_metadata(path).is_ok_and(|m| m.is_dir()) {
                let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o700));
            }
        }
        for (path, is_dir) in created.into_iter().rev() {
            let _ = if is_dir {
                fs::remove_dir(path)
            } else {
                fs::remove_file(path)
            };
        }
    }
    let _ = fs::remove_dir(staging);
    result
}

struct Response(Vec<u8>);
impl Response {
    fn id(&self) -> u32 {
        u32::from_be_bytes(self.0[1..5].try_into().unwrap())
    }
    fn kind(&self) -> u8 {
        self.0[0]
    }
    fn status(&self) -> io::Result<u32> {
        if self.kind() != STATUS {
            return Err(invalid("Unexpected SFTP response"));
        }
        let mut s = &self.0[5..];
        let code = number(&mut s)?;
        if code <= 1 {
            return Ok(code);
        }
        let message = String::from_utf8_lossy(bytes(&mut s)?);
        Err(Error::new(
            match code {
                2 => ErrorKind::NotFound,
                3 => ErrorKind::PermissionDenied,
                8 => ErrorKind::Unsupported,
                _ => ErrorKind::Other,
            },
            format!("SFTP {code}: {message}"),
        ))
    }
    fn expect(&self, kind: u8) -> io::Result<&[u8]> {
        if self.kind() == kind {
            return Ok(&self.0[5..]);
        }
        self.status()?;
        Err(invalid("Unexpected SFTP response"))
    }
    fn ok(self) -> io::Result<()> {
        if self.status()? == 0 {
            Ok(())
        } else {
            Err(invalid("Unexpected end of file"))
        }
    }
}
type ProgressCallback = extern "C" fn(*mut std::ffi::c_void, *const u8, usize, u64, u64);
type Progress = Option<(ProgressCallback, *mut std::ffi::c_void)>;

fn report(progress: Progress, path: &str, done: u64, total: Option<u64>) {
    if let Some((callback, context)) = progress {
        callback(
            context,
            path.as_ptr(),
            path.len(),
            done,
            total.unwrap_or(u64::MAX),
        );
    }
}

fn write_packet(input: &mut ChildStdin, packet: &[u8]) -> io::Result<()> {
    input.write_all(&(packet.len() as u32).to_be_bytes())?;
    input.write_all(packet)?;
    input.flush()
}

fn request_packet(sequence: &mut u32, kind: u8, args: &[&[u8]], tail: &[u8]) -> Vec<u8> {
    *sequence = sequence.wrapping_add(1);
    let mut p =
        Vec::with_capacity(5 + args.iter().map(|s| 4 + s.len()).sum::<usize>() + tail.len());
    p.push(kind);
    p.extend(sequence.to_be_bytes());
    for arg in args {
        string(&mut p, arg);
    }
    p.extend(tail);
    p
}

struct Reader {
    output: ChildStdout,
    diagnostics: Receiver<Vec<u8>>,
}

pub struct XSftp {
    progress: Progress,
    transport: XSftpCancel,
    input: ChildStdin,
    reader: Reader,
    sequence: u32,
    endpoint: String,
    retry_root: Option<PathBuf>,
}
impl Drop for XSftp {
    fn drop(&mut self) {
        self.transport.reap();
    }
}
impl XSftp {
    fn open(
        host: &str,
        port: u16,
        identity: &str,
        control: &str,
        _password_ref: &str,
        proxy: &str,
        token: XSftpCancel,
    ) -> io::Result<Self> {
        let cmd = ssh_command(host, port, identity, control, _password_ref, proxy)?;
        Self::subsystem(cmd, host, port, identity, token)
    }

    fn subsystem(
        mut cmd: Command,
        host: &str,
        port: u16,
        identity: &str,
        token: XSftpCancel,
    ) -> io::Result<Self> {
        cmd.args(["-s", "--", host, "sftp"]);
        let mut client = Self::start_with_token(cmd, token)?;
        client.endpoint = format!("{host}:{port}:{identity}");
        Ok(client)
    }
    #[cfg(all(test, target_os = "macos"))]
    fn start(cmd: Command) -> io::Result<Self> {
        Self::start_with_token(cmd, XSftpCancel::default())
    }
    fn start_with_token(mut cmd: Command, token: XSftpCancel) -> io::Result<Self> {
        let mut child = cmd
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()?;
        let input = child.stdin.take().unwrap();
        let output = child.stdout.take().unwrap();
        let mut err = child.stderr.take().unwrap();
        token.attach(child)?;
        let (send, diagnostics) = mpsc::channel();
        std::thread::spawn(move || {
            let mut log = Vec::new();
            let _ = (&mut err).take(16384).read_to_end(&mut log);
            let _ = io::copy(&mut err, &mut io::sink());
            let _ = send.send(log);
        });
        let mut client = Self {
            transport: token,
            input,
            reader: Reader {
                output,
                diagnostics,
            },
            sequence: 0,
            endpoint: String::new(),
            progress: None,
            retry_root: resume::cache_root(),
        };
        #[cfg(target_os = "macos")]
        {
            // xst is launched by AppKit, not Rust's runtime. A disconnected
            // SSH pipe must return EPIPE instead of terminating the terminal.
            use std::os::fd::AsRawFd;
            unsafe extern "C" {
                fn fcntl(fd: i32, cmd: i32, ...) -> i32;
            }
            const F_SETNOSIGPIPE: i32 = 73; // Darwin sys/fcntl.h
            if unsafe { fcntl(client.input.as_raw_fd(), F_SETNOSIGPIPE, 1_i32) } == -1 {
                return Err(Error::last_os_error());
            }
        }
        write_packet(&mut client.input, &[1, 0, 0, 0, 3])?;
        let version = client.reader.read_packet()?;
        if !version.starts_with(&[2, 0, 0, 0, 3]) {
            return Err(invalid("SFTP v3 subsystem unavailable"));
        }
        Ok(client)
    }
}
impl Reader {
    fn read_packet(&mut self) -> io::Result<Vec<u8>> {
        let mut len = [0; 4];
        if let Err(e) = self.output.read_exact(&mut len) {
            if let Ok(log) = self.diagnostics.recv_timeout(Duration::from_millis(250))
                && !log.is_empty()
            {
                return Err(Error::other(
                    String::from_utf8_lossy(&log).trim().to_string(),
                ));
            }
            return Err(e);
        }
        let size = u32::from_be_bytes(len) as usize;
        if !(5..=MAX_PACKET).contains(&size) {
            return Err(invalid("Invalid SFTP packet size"));
        }
        let mut packet = vec![0; size];
        self.output.read_exact(&mut packet)?;
        Ok(packet)
    }
}
impl XSftp {
    fn request(&mut self, kind: u8, args: &[&[u8]], tail: &[u8]) -> io::Result<Response> {
        let p = request_packet(&mut self.sequence, kind, args, tail);
        write_packet(&mut self.input, &p)?;
        let reply = Response(self.reader.read_packet()?);
        if reply.id() != self.sequence {
            self.transport.cancel();
            return Err(invalid("Mismatched SFTP response ID"));
        }
        Ok(reply)
    }
    fn realpath(&mut self, path: &str) -> io::Result<String> {
        let r = self.request(REALPATH, &[path.as_bytes()], &[])?;
        let mut s = r.expect(NAME)?;
        if number(&mut s)? != 1 {
            return Err(invalid("Expected one SFTP path"));
        }
        text(&mut s)
    }
    fn stat(&mut self, path: &str) -> io::Result<Attributes> {
        let r = self.request(LSTAT, &[path.as_bytes()], &[])?;
        attrs(&mut r.expect(ATTRS)?)
    }
    fn with_handle<T>(
        &mut self,
        op: u8,
        path: &str,
        tail: &[u8],
        work: impl FnOnce(&mut Self, &[u8]) -> io::Result<T>,
    ) -> io::Result<T> {
        let r = self.request(op, &[path.as_bytes()], tail)?;
        let handle = bytes(&mut r.expect(HANDLE)?)?;
        let value = work(self, handle);
        let closed = self.request(CLOSE, &[handle], &[]).and_then(Response::ok);
        let value = value?;
        closed?;
        Ok(value)
    }
    fn list(&mut self, path: &str) -> io::Result<Vec<(String, Attributes)>> {
        self.with_handle(OPENDIR, path, &[], |c, h| {
            let mut entries = Vec::new();
            let mut listing_bytes = 0;
            loop {
                let r = c.request(READDIR, &[h], &[])?;
                if r.kind() == STATUS && r.status()? == 1 {
                    break;
                }
                let mut s = r.expect(NAME)?;
                listing_bytes += s.len();
                if listing_bytes > 64 * 1024 * 1024 {
                    return Err(invalid("Directory listing exceeds 64 MiB"));
                }
                let count = number(&mut s)?;
                if count == 0 {
                    return Err(invalid("Empty SFTP directory response"));
                }
                for _ in 0..count {
                    let name = text(&mut s)?;
                    bytes(&mut s)?;
                    let attr = attrs(&mut s)?;
                    if matches!(name.as_str(), "." | "..") {
                        continue;
                    }
                    if name.is_empty() || name.contains('/') {
                        return Err(invalid("Invalid SFTP directory entry"));
                    }
                    entries.push((name, attr));
                }
            }
            Ok(entries)
        })
    }
    fn upload(&mut self, local: &Path, remote: &str) -> io::Result<()> {
        entry_path(remote)?;
        self.require_absent(remote)?;
        let meta = fs::symlink_metadata(local)?;
        if resume::regular(&meta) && meta.modified().is_ok() {
            return self.send_file(local, remote);
        }
        // Publish only after CLOSE and all child transfers succeed. If the link
        // drops, a partial tree cannot be mistaken for the requested destination.
        let token = RandomState::new().hash_one((std::process::id(), self.sequence));
        let parent = &remote[..remote.rfind('/').map_or(0, |at| at + 1)];
        let staging = format!("{parent}.xst-upload-{token:016x}");
        self.request(MKDIR, &[staging.as_bytes()], &mode_attrs(0o700))?
            .ok()?;
        let temp = join(&staging, "payload");
        let mut created = Vec::new();
        let result = self
            .upload_tree(local, &temp, 0, &mut created)
            .and_then(|()| self.rename(&temp, remote));
        if result.is_err() {
            #[cfg(unix)]
            for (path, is_dir) in &created {
                if *is_dir && self.stat(path).is_ok_and(|a| a.kind == DIR) {
                    let _ = self.request(SETSTAT, &[path.as_bytes()], &mode_attrs(0o700));
                }
            }
            for (path, is_dir) in created.into_iter().rev() {
                // Roll back only names we exclusively created. Never recursively
                // remove another client's additions to this directory.
                let _ = self.request(if is_dir { RMDIR } else { REMOVE }, &[path.as_bytes()], &[]);
            }
        }
        let _ = self.request(RMDIR, &[staging.as_bytes()], &[]);
        result
    }
    fn upload_tree(
        &mut self,
        local: &Path,
        remote: &str,
        depth: usize,
        created: &mut Vec<(String, bool)>,
    ) -> io::Result<()> {
        depth_ok(depth)?;
        entry_path(remote)?;
        let meta = fs::symlink_metadata(local)?;
        #[cfg(windows)]
        if std::os::windows::fs::MetadataExt::file_attributes(&meta) & 0x400 != 0 {
            return Err(invalid("Cannot transfer a Windows reparse point"));
        }
        if meta.is_dir() && !meta.is_symlink() {
            report(self.progress, &local.to_string_lossy(), 0, None);
            self.request(MKDIR, &[remote.as_bytes()], &mode_attrs(0o700))?
                .ok()?;
            created.push((remote.to_owned(), true));
            for entry in fs::read_dir(local)? {
                let e = entry?;
                let name = e.file_name();
                let name = name
                    .to_str()
                    .ok_or_else(|| invalid("File name is not UTF-8"))?;
                self.upload_tree(&e.path(), &join(remote, name), depth + 1, created)?;
            }
            #[cfg(unix)]
            self.request(
                SETSTAT,
                &[remote.as_bytes()],
                &mode_attrs(meta.permissions().mode()),
            )?
            .ok()?;
            return Ok(());
        }
        if !meta.is_file() || meta.is_symlink() {
            return Err(invalid(
                "Only regular files and directories can be transferred",
            ));
        }
        let mut input = File::open(local)?;
        let mut flags = (0x02u32 | 0x08 | 0x20).to_be_bytes().to_vec(); // WRITE | CREATE | EXCL
        flags.extend(mode_attrs(0o600));
        self.with_handle(OPEN, remote, &flags, |c, h| {
            created.push((remote.to_owned(), false));
            c.write_chunks(h, &mut input, &mut 0, meta.len(), &local.to_string_lossy())?;
            #[cfg(unix)]
            c.request(FSETSTAT, &[h], &mode_attrs(meta.permissions().mode()))?
                .ok()?;
            Ok(())
        })
    }
    fn download(&mut self, remote: &str, local: &Path) -> io::Result<()> {
        entry_path(remote)?;
        local_name(remote.rsplit('/').next().unwrap_or(""))?;
        let source = self.stat(remote)?;
        if source.kind == FILE && source.has_size && source.modified.is_some() {
            return self.receive_file(remote, &download_target(local)?, source);
        }
        stage_download(local, |payload, created| {
            self.download_tree(remote, payload, 0, created)
        })
    }
    fn download_tree(
        &mut self,
        remote: &str,
        local: &Path,
        depth: usize,
        created: &mut Vec<(PathBuf, bool)>,
    ) -> io::Result<()> {
        depth_ok(depth)?;
        entry_path(remote)?;
        local_name(remote.rsplit('/').next().unwrap_or(""))?;
        let attr = self.stat(remote)?;
        match attr.kind {
            DIR => {
                report(self.progress, remote, 0, None);
                private_directory(local)?;
                created.push((local.to_owned(), true));
                for (name, _) in self.list(remote)? {
                    self.download_tree(
                        &join(remote, &name),
                        &local.join(local_name(&name)?),
                        depth + 1,
                        created,
                    )?;
                }
                #[cfg(unix)]
                fs::set_permissions(local, fs::Permissions::from_mode(attr.mode))?;
                Ok(())
            }
            FILE => {
                let mut options = OpenOptions::new();
                options.write(true).create_new(true);
                #[cfg(unix)]
                options.mode(0o600);
                let mut out = options.open(local)?;
                created.push((local.to_owned(), false));
                self.with_handle(OPEN, remote, &[0, 0, 0, 1, 0, 0, 0, 0], |c, h| {
                    c.read_chunks(
                        h,
                        &mut out,
                        &mut 0,
                        attr.has_size.then_some(attr.size),
                        remote,
                    )?;
                    out.flush()
                })?;
                #[cfg(unix)]
                out.set_permissions(fs::Permissions::from_mode(attr.mode))?;
                Ok(())
            }
            _ => Err(invalid(
                "Only regular files and directories can be transferred",
            )),
        }
    }
    fn require_absent(&mut self, path: &str) -> io::Result<()> {
        match self.stat(path) {
            Ok(_) => Err(Error::new(
                ErrorKind::AlreadyExists,
                format!("Destination already exists: {path}"),
            )),
            Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e),
        }
    }
    fn mkdir(&mut self, path: &str) -> io::Result<()> {
        entry_path(path)?;
        self.request(MKDIR, &[path.as_bytes()], &mode_attrs(0o700))?
            .ok()
    }
    fn rename(&mut self, from: &str, to: &str) -> io::Result<()> {
        entry_path(from)?;
        entry_path(to)?;
        self.require_absent(to)?;
        self.request(RENAME, &[from.as_bytes(), to.as_bytes()], &[])?
            .ok()
    }
    fn remove(&mut self, path: &str, depth: usize) -> io::Result<()> {
        depth_ok(depth)?;
        entry_path(path)?;
        let op = if self.stat(path)?.kind == DIR {
            for (name, _) in self.list(path)? {
                self.remove(&join(path, &name), depth + 1)?;
            }
            RMDIR
        } else {
            REMOVE
        };
        self.request(op, &[path.as_bytes()], &[])?.ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn windows_proxy_option_uses_only_validated_endpoints() {
        for url in [
            "http://proxy:8080",
            "https://127.0.0.1:443",
            "socks5://[::1]:1080",
        ] {
            let option = proxy_option(url).unwrap();
            assert!(option.ends_with(&format!("xst-proxy.exe\" {url} %h %p")));
        }
        let id = "80B6974C-A395-4F4D-B829-0590E3C11E40";
        let authenticated = proxy_option(&format!("https://proxy:443#{id}")).unwrap();
        assert!(authenticated.ends_with(&format!(" https://proxy:443 %h %p {id}")));
        for url in [
            "https://proxy:443#bad reference",
            "ftp://a:1",
            "http://a:0",
            "http://a:65536",
            "https://a:1 -v",
            "socks5://x@y:9",
            "http://%h:9",
        ] {
            assert!(proxy_option(url).is_err());
        }
    }

    struct TestDir(PathBuf);
    impl TestDir {
        fn new() -> Self {
            let root = std::env::temp_dir().join(format!(
                "xst-sftp-{:016x}",
                RandomState::new().hash_one(std::process::id())
            ));
            private_directory(&root).unwrap();
            Self(root)
        }
    }
    impl Drop for TestDir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn peer(root: &Path, cutoff: usize) -> XSftp {
        peer_mode(root, cutoff, "")
    }

    fn peer_mode(root: &Path, cutoff: usize, mode: &str) -> XSftp {
        let mut cmd = Command::new(if cfg!(windows) { "python" } else { "python3" });
        cmd.current_dir(root)
            .arg("-I")
            .arg(concat!(env!("CARGO_MANIFEST_DIR"), "/tests/sftp_peer.py"))
            .arg(cutoff.to_string())
            .arg(mode);
        let mut client = XSftp::start_with_token(cmd, XSftpCancel::default()).unwrap();
        client.endpoint = root.to_string_lossy().into_owned();
        client.retry_root = Some(root.join("config"));
        client
    }

    #[test]
    fn pipeline_orders_replies_fills_short_reads_and_retries_from_first_gap() {
        for mode in ["reverse", "hole"] {
            for upload in [true, false] {
                let root = TestDir::new();
                let local = root.0.join("local");
                let remote = root.0.join("remote");
                let (source, target) = if upload {
                    (&local, &remote)
                } else {
                    (&remote, &local)
                };
                let data = (0..CHUNK * 17 + 37)
                    .map(|i| (i % 251) as u8)
                    .collect::<Vec<_>>();
                fs::write(source, &data).unwrap();
                let mut client = peer_mode(&root.0, usize::MAX, mode);
                let transfer = |client: &mut XSftp| {
                    if upload {
                        client.upload(&local, "remote")
                    } else {
                        client.download("remote", &local)
                    }
                };
                if mode == "hole" {
                    assert_eq!(
                        transfer(&mut client).unwrap_err().kind(),
                        ErrorKind::PermissionDenied
                    );
                    assert!(!target.exists());
                    // The remaining responses (including later successful writes)
                    // must not interfere with CLOSE or the next command.
                    if upload {
                        let dir = fs::read_dir(&root.0)
                            .unwrap()
                            .flatten()
                            .find(|e| e.file_name().to_string_lossy().starts_with(".xst-upload-"))
                            .unwrap();
                        let name = format!("{}/payload", dir.file_name().to_string_lossy());
                        assert!(client.stat(&name).unwrap().size > 2 * CHUNK as u64);
                    } else {
                        assert_eq!(client.stat("remote").unwrap().size, data.len() as u64);
                    }
                    let log = root.0.join("offsets");
                    fs::write(&log, "").unwrap();
                    transfer(&mut client).unwrap();
                    let op = if upload { WRITE } else { READ };
                    assert_eq!(
                        fs::read_to_string(log).unwrap().lines().next().unwrap(),
                        format!("{op} {CHUNK}")
                    );
                } else {
                    transfer(&mut client).unwrap();
                }
                assert_eq!(fs::read(target).unwrap(), data);
            }
        }
    }

    #[test]
    fn pipeline_rejects_wrong_ids_and_changed_download_lengths() {
        for mode in ["wrong-id", "grow", "shrink"] {
            let root = TestDir::new();
            let local = root.0.join("local");
            fs::write(root.0.join("remote"), vec![42; CHUNK * 8 + 17]).unwrap();
            let mut client = peer_mode(&root.0, usize::MAX, mode);
            assert_eq!(
                client.download("remote", &local).unwrap_err().kind(),
                ErrorKind::InvalidData
            );
            assert!(!local.exists());
            if mode == "wrong-id" {
                assert!(client.stat("remote").is_err());
            }
        }
    }

    #[test]
    fn cancelling_a_stalled_pipeline_unblocks_both_pipes() {
        for upload in [true, false] {
            let root = TestDir::new();
            let local = root.0.join("local");
            let remote = root.0.join("remote");
            fs::write(if upload { &local } else { &remote }, vec![7; CHUNK * 16]).unwrap();
            let mut client = peer_mode(&root.0, usize::MAX, "stall");
            let token = client.transport.clone();
            let log = root.0.join("offsets");
            let cancel = std::thread::spawn(move || {
                for _ in 0..500 {
                    if log.exists() {
                        break;
                    }
                    std::thread::sleep(Duration::from_millis(5));
                }
                token.cancel();
                assert!(log.exists());
            });
            let result = if upload {
                client.upload(&local, "remote")
            } else {
                client.download("remote", &local)
            };
            cancel.join().unwrap();
            assert!(result.is_err());
            let target = if upload { remote } else { local };
            assert!(!target.exists());
            assert!(!root.0.join("timeout").exists());
        }
    }

    #[test]
    fn remote_move_refuses_overwrite_and_never_transfers_bytes() {
        let root = TestDir::new();
        let src = root.0.join("report.txt");
        let dst = root.0.join("docs/report.txt");
        fs::create_dir(root.0.join("docs")).unwrap();
        fs::write(&src, b"original").unwrap();
        let mut s = peer(&root.0, 0);
        s.rename("report.txt", "docs/report.txt").unwrap();
        assert!(!src.exists());
        fs::write(&src, b"new").unwrap();
        assert!(s.rename("report.txt", "docs/report.txt").is_err());
        assert_eq!(fs::read(src).unwrap(), b"new");
        assert_eq!(fs::read(dst).unwrap(), b"original");
        assert!(!root.0.join("offsets").exists());
    }

    #[test]
    fn transfer_reports_resumed_offsets() {
        type Samples = Vec<(String, u64, u64)>;
        extern "C" fn record(
            ctx: *mut std::ffi::c_void,
            path: *const u8,
            len: usize,
            done: u64,
            total: u64,
        ) {
            // The session borrows both buffers synchronously on the test thread.
            unsafe {
                let name = String::from_utf8_lossy(std::slice::from_raw_parts(path, len));
                (*(ctx as *mut Samples)).push((name.into_owned(), done, total));
            }
        }
        for upload in [true, false] {
            let root = TestDir::new();
            let local = root.0.join("local");
            let remote = root.0.join("remote");
            let size = CHUNK * 4 + 9;
            fs::write(if upload { &local } else { &remote }, vec![7; size]).unwrap();
            let mut samples = Samples::new();
            for cutoff in [CHUNK * 2, usize::MAX] {
                samples.clear();
                let mut s = peer(&root.0, cutoff);
                s.progress = Some((record, std::ptr::from_mut(&mut samples).cast()));
                let result = if upload {
                    s.upload(&local, "remote")
                } else {
                    s.download("remote", &local)
                };
                assert_eq!(result.is_ok(), cutoff == usize::MAX);
            }
            assert!(samples[0].1 > 0);
            assert_eq!(samples.last().unwrap().1, size as u64);
            assert!(samples.windows(2).all(|p| p[0].1 <= p[1].1));
            let name = if upload {
                local.to_str().unwrap()
            } else {
                "remote"
            };
            assert!(samples.iter().all(|p| p.0 == name && p.2 == size as u64));
        }
    }

    #[test]
    fn resume_after_disconnect() {
        for upload in [true, false] {
            for scenario in ["resume", "corrupt", "changed source", "second disconnect"] {
                let root = TestDir::new();
                let local = root.0.join("local");
                let remote = root.0.join("remote");
                let (source, target) = if upload {
                    (&local, &remote)
                } else {
                    (&remote, &local)
                };
                let mut data = (0..CHUNK * 5 + 17)
                    .map(|i| (i % 251) as u8)
                    .collect::<Vec<_>>();
                fs::write(source, &data).unwrap();
                let transfer = |cutoff| {
                    let mut s = peer(&root.0, cutoff);
                    if upload {
                        s.upload(&local, "remote")
                    } else {
                        s.download("remote", &local)
                    }
                };
                let cut = CHUNK * 3;
                assert!(transfer(cut).is_err());
                assert!(!target.exists());
                if scenario == "corrupt" {
                    // Corrupt the overlap without changing either file size.
                    let dir = fs::read_dir(&root.0)
                        .unwrap()
                        .flatten()
                        .find(|e| e.file_name().to_string_lossy().starts_with(".xst-"))
                        .unwrap();
                    let mut damaged = data[..cut].to_vec();
                    damaged[cut - 1] ^= 1;
                    fs::write(dir.path().join("payload"), damaged).unwrap();
                }
                if scenario == "changed source" {
                    data.push(42);
                    fs::write(source, &data).unwrap();
                }
                if scenario == "second disconnect" {
                    assert!(transfer(cut + CHUNK).is_err());
                    assert!(!target.exists());
                }
                let log = root.0.join("offsets");
                fs::write(&log, "").unwrap();
                transfer(usize::MAX).unwrap();
                let op = if upload { 6 } else { 5 };
                let expected = match scenario {
                    "resume" => cut,
                    "second disconnect" => cut + CHUNK,
                    _ => 0,
                };
                assert_eq!(
                    fs::read_to_string(log).unwrap().lines().next().unwrap(),
                    format!("{op} {expected}")
                );
                assert_eq!(fs::read(target).unwrap(), data);
                assert!(transfer(usize::MAX).is_err());
                assert!(
                    fs::read_dir(root.0.join("config/sftp"))
                        .unwrap()
                        .next()
                        .is_none()
                );
            }
        }
    }

    #[cfg(any(target_os = "macos", target_os = "linux", windows))]
    #[test]
    fn download_does_not_replace_a_competing_file_or_directory() {
        let root = TestDir::new();
        let file = root.0.join("file");
        let result = stage_download(&file, |temp, created| {
            assert!(!file.exists());
            fs::write(temp, b"download")?;
            created.push((temp.to_owned(), false));
            std::thread::scope(|scope| {
                scope
                    .spawn(|| fs::write(&file, b"other writer"))
                    .join()
                    .unwrap()
            })
        });
        assert!(result.is_err());
        assert_eq!(fs::read(file).unwrap(), b"other writer");

        let dir = root.0.join("folder");
        let result = stage_download(&dir, |temp, created| {
            assert!(!dir.exists());
            private_directory(temp)?;
            created.push((temp.to_owned(), true));
            let entry = temp.join("downloaded");
            fs::write(&entry, b"download")?;
            created.push((entry, false));
            #[cfg(unix)]
            fs::set_permissions(temp, fs::Permissions::from_mode(0o500))?;
            std::thread::scope(|scope| scope.spawn(|| fs::create_dir(&dir)).join().unwrap())
        });
        assert!(result.is_err());
        assert_eq!(fs::read_dir(dir).unwrap().count(), 0);
        assert_eq!(fs::read_dir(&root.0).unwrap().count(), 2, "staging cleaned");
    }

    #[test]
    fn failed_download_cleans_only_its_own_entries() {
        let root = TestDir::new();
        let target = root.0.join("folder");
        let mut saved = PathBuf::new();
        let result = stage_download(&target, |temp, created| {
            private_directory(temp)?;
            created.push((temp.to_owned(), true));
            let partial = temp.join("partial");
            fs::write(&partial, b"incomplete")?;
            created.push((partial, false));
            saved = temp.join("another-writer");
            fs::write(&saved, b"keep")?;
            Err(Error::other("interrupted"))
        });
        assert!(result.is_err());
        assert!(!target.exists());
        assert_eq!(fs::read(&saved).unwrap(), b"keep");
        assert_eq!(fs::read_dir(saved.parent().unwrap()).unwrap().count(), 1);
    }

    #[test]
    fn paths_and_responses_are_validated_before_use() {
        for name in ["", ".", "..", "dir/file", "/absolute"] {
            assert!(local_name(name).is_err());
        }
        for path in ["/", "dir/", "/root/../", "/home/..", "."] {
            assert!(entry_path(path).is_err());
        }
        for host in ["-V", "user@-J", "@example.org", "x y", "a@b@c", "host;cmd"] {
            assert!(XSftp::open(host, 0, "", "", "", "", XSftpCancel::default()).is_err());
        }
        assert!(attrs(&mut &[0, 0, 0, 1, 0][..]).is_err());
        assert!(text(&mut &[0, 0, 0, 1, 0][..]).is_err());
    }

    #[cfg(windows)]
    #[test]
    fn create_directory_with_local_openssh_server() {
        let Some(server) = std::env::var_os("XST_TEST_SFTP_SERVER") else {
            return;
        };
        let fixture = TestDir::new();
        let mut cmd = Command::new(server);
        cmd.current_dir(&fixture.0);
        let mut client = XSftp::start_with_token(cmd, XSftpCancel::default()).unwrap();
        let root = client.realpath(".").unwrap();
        let target = join(&root, "子目录 with spaces");
        client.mkdir(&target).unwrap();
        assert!(fixture.0.join("子目录 with spaces").is_dir());
        assert!(client.mkdir(&target).is_err());
        assert_eq!(client.realpath(&join(&target, "..")).unwrap(), root);
    }
    #[cfg(target_os = "macos")]
    #[test]
    fn openssh_directory_roundtrip_and_conflicts() {
        use std::os::unix::fs::symlink;
        let fixture = TestDir::new();
        let root = &fixture.0;
        let server = root.join("remote");
        fs::create_dir(&server).unwrap();
        let mut cmd = Command::new("/usr/libexec/sftp-server");
        cmd.arg("-u").arg("077").arg("-d").arg(&server);
        let mut c = XSftp::start(cmd).unwrap();
        let cwd = c.realpath(".").unwrap();
        assert_eq!(
            Path::new(&cwd).canonicalize().unwrap(),
            server.canonicalize().unwrap()
        );
        let source = root.join("source");
        fs::create_dir_all(source.join("子目录")).unwrap();
        fs::create_dir(source.join("empty")).unwrap();
        let name = "子目录/报价 '[x]*.bin";
        let body = (0..(CHUNK * 3 + 17))
            .map(|n| (n % 251) as u8)
            .collect::<Vec<_>>();
        fs::write(source.join(name), &body).unwrap();
        fs::set_permissions(&source, fs::Permissions::from_mode(0o1755)).unwrap();
        for (file, mode) in [("private.key", 0o600), ("deploy.sh", 0o755)] {
            let path = source.join(file);
            fs::write(&path, file.as_bytes()).unwrap();
            fs::set_permissions(path, fs::Permissions::from_mode(mode)).unwrap();
        }
        let uploaded = join(&cwd, "release v1");
        c.upload(&source, &uploaded).unwrap();
        assert!(c.upload(&source, &uploaded).is_err());
        assert_eq!(c.list(&uploaded).unwrap().len(), 4);
        let renamed = join(&cwd, "归档");
        c.rename(&uploaded, &renamed).unwrap();
        let local = root.join("copy");
        c.download(&renamed, &local).unwrap();
        for dir in [&server.join("归档"), &local] {
            for (path, mode) in [
                (dir.to_owned(), 0o755),
                (dir.join("private.key"), 0o600),
                (dir.join("deploy.sh"), 0o755),
            ] {
                assert_eq!(
                    fs::metadata(&path).unwrap().permissions().mode() & 0o7777,
                    mode,
                    "{}",
                    path.display()
                );
            }
        }
        assert_eq!(fs::read(local.join(name)).unwrap(), body);
        assert!(local.join("empty").is_dir());
        let existing = root.join("exists");
        fs::write(&existing, b"old").unwrap();
        assert!(c.download(&join(&renamed, name), &existing).is_err());
        assert_eq!(fs::read(&existing).unwrap(), b"old");
        assert!(c.upload(&existing, &join(&renamed, name)).is_err());
        assert_eq!(fs::read(server.join("归档").join(name)).unwrap(), body);
        assert!(
            c.rename(&join(&renamed, "empty"), &join(&renamed, "子目录"))
                .is_err()
        );
        symlink(&existing, source.join("link")).unwrap();
        assert!(c.upload(&source, &uploaded).is_err());
        assert!(!server.join("release v1").exists());
        symlink(&existing, server.join("归档/link")).unwrap();
        let interrupted = root.join("partial");
        assert!(c.download(&renamed, &interrupted).is_err());
        assert!(!interrupted.exists());
        c.remove(&renamed, 0).unwrap();
        assert!(c.list(&cwd).unwrap().is_empty());
        assert_eq!(fs::read(&existing).unwrap(), b"old");
    }
}
