//! Offline OTP. Keys are kept by the platform credential store, never by the terminal grid.
use data_encoding::BASE32_NOPAD;
use hmac::{Hmac, KeyInit, Mac};
use serde::Serialize;
use std::{
    collections::HashMap,
    ffi::{CStr, CString, c_char},
    ptr,
};

#[derive(Serialize)]
struct Account {
    name: String,
    secret: String,
    algorithm: String,
    digits: u32,
    period: u32,
    counter: Option<u64>,
}

fn key(secret: &str) -> Option<Vec<u8>> {
    if secret.len() > 1024 {
        return None;
    }
    let cleaned: String = secret
        .chars()
        .filter(|c| !c.is_ascii_whitespace() && *c != '-')
        .collect();
    let bytes = BASE32_NOPAD
        .decode(
            cleaned
                .trim_end_matches('=')
                .to_ascii_uppercase()
                .as_bytes(),
        )
        .ok()?;
    (!bytes.is_empty() && bytes.len() <= 256).then_some(bytes)
}

fn code(secret: &str, algorithm: &str, digits: u32, factor: u64) -> Option<u32> {
    if !matches!(digits, 6..=8) {
        return None;
    }
    let key = key(secret)?;
    macro_rules! digest {
        ($hash:ty) => {{
            let mut mac = Hmac::<$hash>::new_from_slice(&key).ok()?;
            mac.update(&factor.to_be_bytes());
            mac.finalize().into_bytes().to_vec()
        }};
    }
    let hash = match algorithm {
        "SHA1" => digest!(sha1::Sha1),
        "SHA256" => digest!(sha2::Sha256),
        "SHA512" => digest!(sha2::Sha512),
        _ => return None,
    };
    let offset = (hash.last()? & 15) as usize;
    let n = u32::from_be_bytes(hash[offset..offset + 4].try_into().ok()?) & 0x7fff_ffff;
    Some(n % 10u32.pow(digits))
}

fn parse(uri: &str) -> Option<Account> {
    if uri.len() > 4096 || uri.contains('#') {
        return None;
    }
    let (location, query) = uri.trim().strip_prefix("otpauth://")?.split_once('?')?;
    let (kind, label) = location.split_once('/')?;
    let mut name = percent_encoding::percent_decode_str(label)
        .decode_utf8()
        .ok()?
        .trim()
        .to_owned();
    let mut params = HashMap::new();
    for (k, v) in form_urlencoded::parse(query.as_bytes()) {
        if params
            .insert(k.to_ascii_lowercase(), v.into_owned())
            .is_some()
        {
            return None;
        }
    }
    if let Some(issuer) = params.get("issuer")
        && !issuer.is_empty()
        && name.split_once(':').is_none_or(|(i, _)| i != issuer)
    {
        name = format!("{issuer}: {name}");
    }
    if name.is_empty() || name.len() > 256 || name.chars().any(char::is_control) {
        return None;
    }
    let secret = BASE32_NOPAD.encode(&key(params.get("secret")?)?);
    let algorithm = params
        .get("algorithm")
        .map_or("SHA1", String::as_str)
        .to_ascii_uppercase()
        .replace('-', "");
    let digits = params
        .get("digits")
        .map_or("6", String::as_str)
        .parse()
        .ok()?;
    let period = params
        .get("period")
        .map_or("30", String::as_str)
        .parse()
        .ok()?;
    if !(1..=86400).contains(&period) || code(&secret, &algorithm, digits, 0).is_none() {
        return None;
    }
    let counter = match kind {
        "totp" => None,
        "hotp" => Some(params.get("counter")?.parse().ok()?),
        _ => return None,
    };
    Some(Account {
        name,
        secret,
        algorithm,
        digits,
        period,
        counter,
    })
}

fn json(account: Option<Account>) -> *mut c_char {
    account
        .and_then(|a| CString::new(serde_json::to_vec(&a).ok()?).ok())
        .map_or(ptr::null_mut(), CString::into_raw)
}
#[unsafe(no_mangle)]
extern "C" fn xst_otp_parse(uri: *const c_char) -> *mut c_char {
    if uri.is_null() {
        return ptr::null_mut();
    }
    json(unsafe { CStr::from_ptr(uri) }.to_str().ok().and_then(parse))
}
#[unsafe(no_mangle)]
extern "C" fn xst_otp_code(
    secret: *const c_char,
    algo: *const c_char,
    digits: u32,
    factor: u64,
) -> u32 {
    if secret.is_null() || algo.is_null() {
        return u32::MAX;
    }
    let (Ok(key), Ok(algo)) = (
        unsafe { CStr::from_ptr(secret) }.to_str(),
        unsafe { CStr::from_ptr(algo) }.to_str(),
    ) else {
        return u32::MAX;
    };
    code(key, algo, digits, factor).unwrap_or(u32::MAX)
}
#[unsafe(no_mangle)]
extern "C" fn xst_otp_qr(gray: *const u8, width: usize, height: usize) -> *mut c_char {
    if gray.is_null() || !(21..=4096).contains(&width) || !(21..=4096).contains(&height) {
        return ptr::null_mut();
    }
    let pixels = unsafe { std::slice::from_raw_parts(gray, width * height) };
    let mut scanner = quircs::Quirc::default();
    let mut accounts = scanner
        .identify(width, height, pixels)
        .flatten()
        .filter_map(|symbol| {
            let data = symbol.decode().ok()?;
            parse(std::str::from_utf8(&data.payload).ok()?)
        });
    let first = accounts.next();
    if accounts.next().is_some() {
        return ptr::null_mut();
    }
    json(first)
}
#[unsafe(no_mangle)]
extern "C" fn xst_otp_free(s: *mut c_char) {
    if !s.is_null() {
        drop(unsafe { CString::from_raw(s) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rfc_vectors() {
        let key = "12345678901234567890";
        let base = BASE32_NOPAD.encode(key.as_bytes());
        for (counter, n) in [
            755224, 287082, 359152, 969429, 338314, 254676, 287922, 162583, 399871, 520489,
        ]
        .into_iter()
        .enumerate()
        {
            assert_eq!(code(&base, "SHA1", 6, counter as u64), Some(n));
        }
        for (algo, len, n) in [
            ("SHA1", 20, 94287082),
            ("SHA256", 32, 46119246),
            ("SHA512", 64, 90693936),
        ] {
            let secret = BASE32_NOPAD.encode(&key.repeat(4).as_bytes()[..len]);
            assert_eq!(code(&secret, algo, 8, 59 / 30), Some(n));
        }
    }
    #[test]
    fn uri_parameters() {
        let uri = "otpauth://totp/test%40example.org?issuer=Demo&secret=JBSWY3DPEHPK3PXP";
        let a = parse(&format!("{uri}&digits=8&period=60&algorithm=SHA256")).unwrap();
        assert_eq!(a.name, "Demo: test@example.org");
        assert_eq!((a.period, a.digits, a.counter), (60, 8, None));
        assert!(parse(&uri.replace("totp", "hotp")).is_none());
        assert_eq!(
            parse(&format!("{}&counter=9", uri.replace("totp", "hotp")))
                .unwrap()
                .counter,
            Some(9)
        );
        for extra in ["&period=0", "&algorithm=MD5", "&digits=11", "&secret=other"] {
            assert!(parse(&format!("{uri}{extra}")).is_none());
        }
        assert!(parse("https://invalid/").is_none());
    }
}
