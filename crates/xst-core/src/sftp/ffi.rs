use super::*;
use std::ffi::{CStr, CString, c_char, c_void};
use std::ptr;

fn argument<'a>(value: *const c_char) -> io::Result<&'a str> {
    if value.is_null() {
        return Err(invalid("Missing argument"));
    }
    unsafe { CStr::from_ptr(value) }
        .to_str()
        .map_err(|_| invalid("Invalid UTF-8 argument"))
}
fn owned(value: &str) -> *mut c_char {
    CString::new(value.replace('\0', "�")).unwrap().into_raw()
}
fn result(operation: impl FnOnce() -> io::Result<()>) -> *mut c_char {
    match operation() {
        Ok(()) => ptr::null_mut(),
        Err(e) => owned(&e.to_string()),
    }
}
fn session<'a>(s: *mut XSftp) -> io::Result<&'a mut XSftp> {
    unsafe { s.as_mut() }.ok_or_else(|| invalid("SFTP session is not connected"))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_open(
    host: *const c_char,
    port: u16,
    identity: *const c_char,
    control: *const c_char,
    error: *mut *mut c_char,
) -> *mut XSftp {
    xst_sftp_open_cancellable(host, port, identity, control, ptr::null(), error)
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_cancel_new() -> *mut XSftpCancel {
    Box::into_raw(Box::new(XSftpCancel::default()))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_cancel(token: *const XSftpCancel) {
    if let Some(token) = unsafe { token.as_ref() } {
        token.cancel();
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_cancel_free(token: *mut XSftpCancel) {
    if !token.is_null() {
        drop(unsafe { Box::from_raw(token) });
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_open_cancellable(
    host: *const c_char,
    port: u16,
    identity: *const c_char,
    control: *const c_char,
    token: *const XSftpCancel,
    error: *mut *mut c_char,
) -> *mut XSftp {
    xst_sftp_open_auth(host, port, identity, control, ptr::null(), token, error)
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_open_auth(
    host: *const c_char,
    port: u16,
    identity: *const c_char,
    control: *const c_char,
    password_ref: *const c_char,
    token: *const XSftpCancel,
    error: *mut *mut c_char,
) -> *mut XSftp {
    xst_sftp_open_proxy(
        host,
        port,
        identity,
        control,
        password_ref,
        ptr::null(),
        token,
        error,
    )
}

#[cfg(windows)]
#[unsafe(no_mangle)]
extern "C" fn xst_ssh_proxy_option(proxy: *const c_char) -> *mut c_char {
    argument(proxy)
        .and_then(proxy_option)
        .map_or(ptr::null_mut(), |s| owned(&s))
}

#[unsafe(no_mangle)]
extern "C" fn xst_sftp_open_proxy(
    host: *const c_char,
    port: u16,
    identity: *const c_char,
    control: *const c_char,
    password_ref: *const c_char,
    proxy: *const c_char,
    token: *const XSftpCancel,
    error: *mut *mut c_char,
) -> *mut XSftp {
    let mut client = ptr::null_mut();
    let failure = result(|| {
        let s = XSftp::open(
            argument(host)?,
            port,
            if identity.is_null() {
                ""
            } else {
                argument(identity)?
            },
            if control.is_null() {
                ""
            } else {
                argument(control)?
            },
            if password_ref.is_null() {
                ""
            } else {
                argument(password_ref)?
            },
            if proxy.is_null() {
                ""
            } else {
                argument(proxy)?
            },
            unsafe { token.as_ref() }.cloned().unwrap_or_default(),
        )?;
        client = Box::into_raw(Box::new(s));
        Ok(())
    });
    if !error.is_null() {
        unsafe {
            *error = failure;
        }
    } else {
        xst_sftp_free_string(failure);
    }
    client
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_open_login(
    login: *const login::Login,
    directory: *const c_char,
    token: *const XSftpCancel,
    error: *mut *mut c_char,
) -> *mut XSftp {
    let mut client = ptr::null_mut();
    let failure = result(|| {
        let login = unsafe { login.as_ref() }.ok_or_else(|| invalid("Missing SSH login"))?;
        let directory = (!directory.is_null()).then(|| unsafe { CStr::from_ptr(directory) });
        let (cmd, host) = login.command(directory)?;
        let identity = login.transfer_identity(cmd.get_current_dir());
        let session = XSftp::subsystem(
            cmd,
            host,
            login.port,
            &identity,
            unsafe { token.as_ref() }.cloned().unwrap_or_default(),
        )?;
        client = Box::into_raw(Box::new(session));
        Ok(())
    });
    if error.is_null() {
        xst_sftp_free_string(failure);
    } else {
        unsafe {
            *error = failure;
        }
    }
    client
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_set_progress(
    s: *mut XSftp,
    callback: Option<ProgressCallback>,
    context: *mut c_void,
) {
    if let Ok(client) = session(s) {
        client.progress = callback.map(|f| (f, context));
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_close(s: *mut XSftp) {
    if !s.is_null() {
        drop(unsafe { Box::from_raw(s) });
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_free_string(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_realpath(
    s: *mut XSftp,
    path: *const c_char,
    out: *mut *mut c_char,
) -> *mut c_char {
    result(|| {
        let dest = unsafe { out.as_mut() }.ok_or_else(|| invalid("Missing path destination"))?;
        *dest = ptr::null_mut();
        *dest = owned(&session(s)?.realpath(argument(path)?)?);
        Ok(())
    })
}
type ListEntry = extern "C" fn(*mut c_void, *const c_char, u8, u64);
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_list(
    s: *mut XSftp,
    path: *const c_char,
    ctx: *mut c_void,
    callback: Option<ListEntry>,
) -> *mut c_char {
    result(|| {
        let visit = callback.ok_or_else(|| invalid("Missing directory callback"))?;
        for (name, attr) in session(s)?.list(argument(path)?)? {
            let name = CString::new(name).map_err(|_| invalid("Invalid file name"))?;
            visit(ctx, name.as_ptr(), attr.kind, attr.size);
        }
        Ok(())
    })
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_upload(
    s: *mut XSftp,
    local: *const c_char,
    remote: *const c_char,
) -> *mut c_char {
    result(|| session(s)?.upload(Path::new(argument(local)?), argument(remote)?))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_download(
    s: *mut XSftp,
    remote: *const c_char,
    local: *const c_char,
) -> *mut c_char {
    result(|| session(s)?.download(argument(remote)?, Path::new(argument(local)?)))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_mkdir(s: *mut XSftp, path: *const c_char) -> *mut c_char {
    result(|| session(s)?.mkdir(argument(path)?))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_rename(
    s: *mut XSftp,
    from: *const c_char,
    to: *const c_char,
) -> *mut c_char {
    result(|| session(s)?.rename(argument(from)?, argument(to)?))
}
#[unsafe(no_mangle)]
extern "C" fn xst_sftp_remove(s: *mut XSftp, path: *const c_char) -> *mut c_char {
    result(|| session(s)?.remove(argument(path)?, 0))
}
