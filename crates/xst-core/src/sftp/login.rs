//! Extract a connection target from a live OpenSSH client. Never replay
//! a remote command, forwarding flags or arbitrary -o directives.
use std::ffi::{CStr, CString, c_char};
use std::ptr;

pub(crate) struct Login {
    pub(super) destination: CString,
    pub(super) port: u16,
    pub(super) options: Vec<CString>,
}

fn valid_port(value: &str) -> Option<u16> {
    value.parse::<u16>().ok().filter(|p| *p > 0)
}
fn valid_name(value: &str, extra: &[u8]) -> bool {
    !value.is_empty()
        && value.len() <= 255
        && !value.starts_with('-')
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b) || extra.contains(&b))
}

fn parse<'a>(args: impl Iterator<Item = &'a str>) -> Option<Login> {
    let mut args = args;
    let (mut user, mut host, mut port) = (None, None, None);
    let mut options = Vec::new();
    let mut end = false;
    while let Some(arg) = args.next() {
        if !end && arg == "--" {
            end = true;
            continue;
        }
        if !end && let Some(flags) = arg.strip_prefix('-') {
            if flags.is_empty() {
                return None;
            }
            for (i, flag) in flags.char_indices() {
                if "46".contains(flag) {
                    options.push(format!("-{flag}"));
                    continue;
                }
                if "AaCgKkMqTtvXxYy".contains(flag) {
                    continue;
                }
                if !"BbcDEeFIiJLlmopPRSw".contains(flag) {
                    return None;
                }
                let rest = &flags[i + 1..];
                let value = if rest.is_empty() { args.next()? } else { rest };
                if value.is_empty() || value.chars().any(char::is_control) {
                    return None;
                }
                match flag {
                    'p' => {
                        port.get_or_insert(valid_port(value)?);
                    }
                    'l' => {
                        user.get_or_insert(value);
                    }
                    'i' | 'F' | 'S' | 'J' | 'b' | 'B' | 'P' => {
                        if flag == 'J' && !valid_name(value, b"@,:[]%") {
                            return None;
                        }
                        options.extend([format!("-{flag}"), value.to_string()]);
                    }
                    'o' => {
                        let (key, v) = value.split_once(['=', ' ', '\t'])?;
                        let v = v.trim_start_matches(['=', ' ', '\t']);
                        if v.is_empty() {
                            return None;
                        }
                        match key.to_ascii_lowercase().as_str() {
                            "port" => {
                                port.get_or_insert(valid_port(v)?);
                            }
                            "user" => {
                                user.get_or_insert(v);
                            }
                            "sessiontype" if !v.eq_ignore_ascii_case("default") => return None,
                            "remotecommand" if !v.eq_ignore_ascii_case("none") => return None,
                            "proxycommand" | "localcommand" | "knownhostscommand" => return None,
                            "proxyjump" if v != "none" && !valid_name(v, b"@,:[]%") => return None,
                            "hostname"
                            | "hostkeyalias"
                            | "identityfile"
                            | "certificatefile"
                            | "identitiesonly"
                            | "identityagent"
                            | "proxyjump"
                            | "controlpath"
                            | "userknownhostsfile"
                            | "globalknownhostsfile"
                            | "addressfamily"
                            | "bindaddress"
                            | "bindinterface"
                            | "preferredauthentications"
                            | "hostkeyalgorithms"
                            | "pubkeyacceptedalgorithms"
                            | "kexalgorithms"
                            | "ciphers"
                            | "macs" => options.extend(["-o".to_string(), value.to_string()]),
                            _ => {}
                        }
                    }
                    _ => {}
                }
                break;
            }
            continue;
        }
        if host.is_some() {
            return None;
        }
        let uri = arg.strip_prefix("ssh://");
        let address = uri.unwrap_or(arg);
        let mut name = if let Some((login, name)) = address.rsplit_once('@') {
            user.get_or_insert(login);
            name
        } else {
            address
        };
        if uri.is_some() {
            name = name.strip_suffix('/').unwrap_or(name);
            if !name.ends_with(']')
                && let Some((n, p)) = name.rsplit_once(':')
            {
                port.get_or_insert(valid_port(p)?);
                name = n;
            }
        }
        if name.starts_with('[') {
            name = name.strip_prefix('[')?.strip_suffix(']')?;
        }
        if !valid_name(name, b":%") {
            return None;
        }
        host = Some(name);
    }
    let name = host?;
    let destination = match user {
        Some(u) if valid_name(u, b"+") => format!("{u}@{name}"),
        Some(_) => return None,
        None => name.to_owned(),
    };
    Some(Login {
        destination: CString::new(destination).ok()?,
        port: port.unwrap_or(0),
        options: options
            .into_iter()
            .map(CString::new)
            .collect::<Result<_, _>>()
            .ok()?,
    })
}

#[unsafe(no_mangle)]
extern "C" fn xst_ssh_login_parse(bytes: *const u8, length: usize) -> *mut Login {
    if bytes.is_null() || length == 0 || length > 4 * 1024 * 1024 {
        return ptr::null_mut();
    }
    let data = unsafe { std::slice::from_raw_parts(bytes, length) };
    let Ok(text) = std::str::from_utf8(data) else {
        return ptr::null_mut();
    };
    parse(text.split_terminator('\0')).map_or(ptr::null_mut(), |v| Box::into_raw(Box::new(v)))
}
#[unsafe(no_mangle)]
extern "C" fn xst_ssh_login_free(login: *mut Login) {
    if !login.is_null() {
        drop(unsafe { Box::from_raw(login) })
    }
}
#[unsafe(no_mangle)]
extern "C" fn xst_ssh_login_port(login: *const Login) -> u16 {
    unsafe { login.as_ref() }.map_or(0, |login| login.port)
}
#[unsafe(no_mangle)]
extern "C" fn xst_ssh_login_destination(login: *const Login) -> *const c_char {
    unsafe { login.as_ref() }.map_or(ptr::null(), |login| login.destination.as_ptr())
}

impl Login {
    pub(crate) fn command(
        &self,
        directory: Option<&CStr>,
    ) -> std::io::Result<(std::process::Command, &str)> {
        let host = self
            .destination
            .to_str()
            .map_err(|_| super::invalid("Invalid SSH login"))?;
        let mut cmd = super::ssh_command(host, self.port, "", "", "", "")?;
        for arg in &self.options {
            cmd.arg(
                arg.to_str()
                    .map_err(|_| super::invalid("Invalid SSH option"))?,
            );
        }
        if let Some(path) = directory {
            cmd.current_dir(
                path.to_str()
                    .map_err(|_| super::invalid("Invalid working directory"))?,
            );
        }
        Ok((cmd, host))
    }

    // Relative -F and -i paths can refer to different hosts in different working directories.
    pub(super) fn transfer_identity(&self, directory: Option<&std::path::Path>) -> String {
        let key = super::resume::fingerprint((&self.options, directory));
        format!("cli:{key:016x}")
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn interactive_destinations() {
        for (args, dest, port) in [
            (vec!["user@dev"], "user@dev", 0),
            (
                vec!["-vvAp2222", "-i", "key file", "-l", "test", "alias"],
                "test@alias",
                2222,
            ),
            (
                vec!["-oUser=bob", "-o", "Port 2222", "--", "host"],
                "bob@host",
                2222,
            ),
            (vec!["ssh://u@[::1]:8022"], "u@::1", 8022),
            (vec!["dev", "-p", "2200"], "dev", 2200),
            (vec!["-J", "jump", "-F", "config", "host"], "host", 0),
        ] {
            let login = parse(args.into_iter()).unwrap();
            assert_eq!(login.destination.to_str().unwrap(), dest);
            assert_eq!(login.port, port);
        }
    }
    #[test]
    fn transfer_records_follow_alias_configuration() {
        let first = parse(["-F", "config", "dev"].into_iter()).unwrap();
        let second = parse(["-F", "other", "dev"].into_iter()).unwrap();
        let dir = Some(std::path::Path::new("/a"));
        assert_ne!(first.transfer_identity(dir), second.transfer_identity(dir));
        assert_ne!(
            first.transfer_identity(dir),
            first.transfer_identity(Some(std::path::Path::new("/b")))
        );
    }

    #[test]
    fn only_login_flags_survive() {
        let login = parse(
            [
                "-L",
                "8000:localhost:8000",
                "-i",
                "my key",
                "-o",
                "ControlPersist=yes",
                "dev",
            ]
            .into_iter(),
        )
        .unwrap();
        assert_eq!(
            login
                .options
                .iter()
                .map(|a| a.to_str().unwrap())
                .collect::<Vec<_>>(),
            ["-i", "my key"]
        );
        for args in [
            vec!["-N", "dev"],
            vec!["-oSessionType=none", "dev"],
            vec!["-oRemoteCommand=ls", "dev"],
            vec!["-O", "check", "dev"],
            vec!["-W", "a:80", "dev"],
            vec!["-G", "dev"],
            vec!["dev", "uname"],
            vec!["dev", "-s", "sftp"],
            vec!["-oProxyCommand=echo hi", "dev"],
            vec!["bad!name"],
            vec!["-p0", "dev"],
            vec!["--", "-invalid"],
        ] {
            assert!(parse(args.into_iter()).is_none());
        }
    }
}
