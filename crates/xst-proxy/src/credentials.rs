// The system store holds UTF-8 username NUL password. The lookup key binds
// each random reference to the exact proxy protocol, address and port.
use super::Result;

#[cfg(target_os = "macos")]
const SERVICE: &str = "com.quwei.xst.proxy";

#[cfg(target_os = "macos")]
pub fn update(action: &str, key: &str) -> Result<()> {
    use security_framework::passwords::{delete_generic_password, set_generic_password};
    use std::io::Read;
    match action {
        "--store" => {
            let mut data = Vec::new();
            std::io::stdin().take(2049).read_to_end(&mut data)?;
            if data.len() > 2048 {
                return Err("invalid proxy credentials".into());
            }
            parse(&data)?;
            set_generic_password(SERVICE, key, &data)?;
        }
        "--delete" => {
            if let Err(error) = delete_generic_password(SERVICE, key)
                && error.code() != -25300
            {
                return Err(error.into());
            }
        }
        _ => return Err("invalid credential operation".into()),
    }
    Ok(())
}

#[cfg(target_os = "macos")]
pub fn load(key: &str) -> Result<Vec<u8>> {
    use security_framework::passwords::{PasswordOptions, generic_password};
    Ok(generic_password(PasswordOptions::new_generic_password(
        SERVICE, key,
    ))?)
}

#[cfg(windows)]
pub fn load(key: &str) -> Result<Vec<u8>> {
    use windows_sys::Win32::Security::Credentials::{CRED_TYPE_GENERIC, CredFree, CredReadW};
    let name: Vec<_> = format!("xst/proxy/{key}\0").encode_utf16().collect();
    let mut record = std::ptr::null_mut();
    // CredReadW owns the blob until CredFree. Copy only the returned byte count.
    unsafe {
        if CredReadW(name.as_ptr(), CRED_TYPE_GENERIC, 0, &mut record) == 0 {
            return Err(std::io::Error::last_os_error().into());
        }
        let data = if (*record).CredentialBlob.is_null() {
            Vec::new()
        } else {
            std::slice::from_raw_parts(
                (*record).CredentialBlob,
                (*record).CredentialBlobSize as usize,
            )
            .to_vec()
        };
        CredFree(record.cast());
        Ok(data)
    }
}

#[cfg(not(any(windows, target_os = "macos")))]
pub fn load(_: &str) -> Result<Vec<u8>> {
    Err("proxy credential storage unavailable".into())
}

pub fn parse(data: &[u8]) -> Result<(&str, &str)> {
    std::str::from_utf8(data)?
        .split_once('\0')
        .filter(|(user, password)| {
            !user.is_empty() && !password.is_empty() && !password.contains('\0')
        })
        .ok_or_else(|| "invalid proxy credentials".into())
}
