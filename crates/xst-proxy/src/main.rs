//! OpenSSH ProxyCommand. Only the tunnel's binary stream belongs on stdout.
mod credentials;
use base64::{Engine, engine::general_purpose::STANDARD};
use std::{env, io, net::IpAddr, time::Duration};
use tokio::io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio_native_tls::{TlsConnector, native_tls};

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;
trait Stream: AsyncRead + AsyncWrite + Unpin {}
impl<T: AsyncRead + AsyncWrite + Unpin> Stream for T {}

async fn http(
    stream: &mut dyn Stream,
    host: &str,
    port: u16,
    auth: Option<(&str, &str)>,
) -> Result<()> {
    let target = if host.contains(':') {
        format!("[{host}]:{port}")
    } else {
        format!("{host}:{port}")
    };
    let mut request = format!("CONNECT {target} HTTP/1.1\r\nHost: {target}\r\n");
    if let Some((user, password)) = auth {
        if user.contains(':') {
            return Err("invalid HTTP proxy username".into());
        }
        request.push_str("Proxy-Authorization: Basic ");
        STANDARD.encode_string(format!("{user}:{password}"), &mut request);
        request.push_str("\r\n");
    }
    request.push_str("\r\n");
    stream.write_all(request.as_bytes()).await?;
    // Stop exactly at the header boundary: sshd may already have sent its banner.
    let mut header = Vec::new();
    while !header.ends_with(b"\r\n\r\n") {
        if header.len() >= 16384 {
            return Err("oversized CONNECT response".into());
        }
        header.push(stream.read_u8().await?);
    }
    let mut status = header.split(|b| b.is_ascii_whitespace());
    if !matches!(status.next(), Some(b"HTTP/1.1" | b"HTTP/1.0")) {
        return Err("invalid CONNECT response".into());
    }
    let code = std::str::from_utf8(status.next().unwrap_or_default())?.parse::<u16>()?;
    if !(200..300).contains(&code) {
        return Err(format!("CONNECT refused (HTTP {code})").into());
    }
    Ok(())
}

async fn socks(
    stream: &mut dyn Stream,
    host: &str,
    port: u16,
    auth: Option<(&str, &str)>,
) -> Result<()> {
    let method = if auth.is_some() { 2 } else { 0 };
    stream.write_all(&[5, 1, method]).await?;
    if stream.read_u16().await? != (0x0500 | u16::from(method)) {
        return Err("SOCKS5 authentication method refused".into());
    }
    if let Some((user, password)) = auth {
        let mut login = vec![1, u8::try_from(user.len())?];
        login.extend(user.as_bytes());
        login.push(u8::try_from(password.len())?);
        login.extend(password.as_bytes());
        stream.write_all(&login).await?;
        if stream.read_u16().await? != 0x0100 {
            return Err("SOCKS5 authentication failed".into());
        }
    }
    let mut request = vec![5, 1, 0];
    match host.parse::<IpAddr>() {
        Ok(IpAddr::V4(ip)) => {
            request.push(1);
            request.extend(ip.octets());
        }
        Ok(IpAddr::V6(ip)) => {
            request.push(4);
            request.extend(ip.octets());
        }
        Err(_) => {
            request.extend([3, u8::try_from(host.len())?]);
            request.extend(host.as_bytes());
        }
    }
    request.extend(port.to_be_bytes());
    stream.write_all(&request).await?;
    let mut reply = [0; 4];
    stream.read_exact(&mut reply).await?;
    if reply[..3] != [5, 0, 0] {
        return Err(format!("SOCKS5 connect failed ({})", reply[1]).into());
    }
    let len = match reply[3] {
        1 => 4,
        4 => 16,
        3 => stream.read_u8().await? as usize,
        _ => return Err("invalid SOCKS5 reply".into()),
    };
    stream.read_exact(&mut [0; 257][..len + 2]).await?;
    Ok(())
}

async fn connect(
    proxy: &str,
    host: &str,
    port: u16,
    auth: Option<(&str, &str)>,
) -> Result<Box<dyn Stream>> {
    let (scheme, address) = proxy.split_once("://").ok_or("missing proxy protocol")?;
    let (server, number) = address.rsplit_once(':').ok_or("missing proxy port")?;
    let server = server.trim_matches(['[', ']']);
    let tcp = TcpStream::connect((server, number.parse::<u16>()?)).await?;
    tcp.set_nodelay(true)?;
    let mut stream: Box<dyn Stream> = match scheme {
        "https" => Box::new(
            TlsConnector::from(native_tls::TlsConnector::new()?)
                .connect(server, tcp)
                .await?,
        ),
        "http" | "socks5" => Box::new(tcp),
        _ => return Err("unsupported proxy protocol".into()),
    };
    if scheme == "socks5" {
        socks(&mut *stream, host, port, auth).await?;
    } else {
        http(&mut *stream, host, port, auth).await?;
    }
    Ok(stream)
}

// The settings UI supplies the draft through an anonymous pipe. Credentials
// never travel in argv, and this command cannot look up stored passwords.
async fn test_proxy(input: &[u8]) -> Result<u128> {
    let (url, fields) = input.split_at(input.iter().position(|&b| b == 0).ok_or("missing proxy")?);
    let url = std::str::from_utf8(url)?;
    let auth = match &fields[1..] {
        b"\0" => None,
        pair => Some(credentials::parse(pair)?),
    };
    let start = std::time::Instant::now();
    tokio::time::timeout(
        Duration::from_secs(8),
        connect(url, "github.com", 443, auth),
    )
    .await??;
    Ok(start.elapsed().as_millis())
}

async fn run() -> Result<()> {
    let args: Vec<_> = env::args().skip(1).collect();
    if matches!(args.as_slice(), [action] if action == "--test") {
        let mut input = Vec::new();
        tokio::io::stdin()
            .take(4097)
            .read_to_end(&mut input)
            .await?;
        if input.len() > 4096 {
            return Err("proxy settings too long".into());
        }
        let elapsed = test_proxy(&input).await?;
        println!("{elapsed}");
        return Ok(());
    }
    #[cfg(target_os = "macos")]
    if let [action, key] = args.as_slice() {
        return credentials::update(action, key);
    }
    let [proxy, host, port, rest @ ..] = args.as_slice() else {
        return Err("missing proxy arguments".into());
    };
    let data = match rest {
        [] => None,
        [id] => Some(
            credentials::load(&format!("{proxy}#{id}"))
                .map_err(|_| "proxy credentials unavailable")?,
        ),
        _ => return Err("invalid proxy arguments".into()),
    };
    let auth = data.as_deref().map(credentials::parse).transpose()?;
    let host = host.trim_matches(['[', ']']);
    if host.is_empty()
        || !host
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b".-_:".contains(&b))
    {
        return Err("invalid SSH host".into());
    }
    let tunnel = tokio::time::timeout(
        Duration::from_secs(15),
        connect(proxy, host, port.parse()?, auth),
    )
    .await??;
    let (mut rx, mut tx) = tokio::io::split(tunnel);
    let (mut stdin, mut stdout) = (tokio::io::stdin(), tokio::io::stdout());
    tokio::select! {
        result = tokio::io::copy(&mut stdin,&mut tx) => {result?;}
        result = tokio::io::copy(&mut rx,&mut stdout) => {result?;}
    }
    stdout.flush().await?;
    Ok(())
}

fn main() -> io::Result<()> {
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()?;
    let result = rt.block_on(run());
    // A blocking read from OpenSSH's stdin pipe cannot be cancelled on peer EOF.
    rt.shutdown_background();
    if let Err(error) = result {
        eprintln!("xst-proxy: {error}");
        std::process::exit(1);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use tokio::io::duplex;

    #[tokio::test]
    async fn settings_probe_checks_connect_and_authentication() {
        for (pair, status) in [("\0", 200), ("user\0pass", 200), ("user\0pass", 407)] {
            let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
            let input = format!("http://{}\0{pair}", listener.local_addr().unwrap());
            let peer = async {
                let (mut stream, _) = listener.accept().await.unwrap();
                let mut request = Vec::new();
                while !request.ends_with(b"\r\n\r\n") {
                    request.push(stream.read_u8().await.unwrap());
                }
                let text = String::from_utf8(request).unwrap();
                assert!(text.starts_with("CONNECT github.com:443 HTTP/1.1\r\n"));
                assert_eq!(
                    text.contains("Proxy-Authorization: Basic dXNlcjpwYXNz"),
                    pair != "\0"
                );
                stream
                    .write_all(format!("HTTP/1.1 {status} test\r\n\r\n").as_bytes())
                    .await
                    .unwrap();
            };
            let (result, ()) = tokio::join!(test_proxy(input.as_bytes()), peer);
            assert_eq!(result.is_ok(), status == 200);
        }
        assert!(
            test_proxy(b"http://localhost:80\0username\0")
                .await
                .is_err()
        );
    }

    #[tokio::test]
    async fn connect_preserves_pipelined_banner_and_formats_ipv6() {
        let (mut client, mut proxy) = duplex(256);
        proxy
            .write_all(b"HTTP/1.1 200 OK\r\nX: y\r\n\r\nSSH-")
            .await
            .unwrap();
        http(&mut client, "::1", 2222, None).await.unwrap();
        let expected = b"CONNECT [::1]:2222 HTTP/1.1\r\nHost: [::1]:2222\r\n\r\n";
        let mut request = [0; 128];
        let n = proxy.read(&mut request).await.unwrap();
        assert_eq!(&request[..n], expected);
        let mut banner = [0; 4];
        client.read_exact(&mut banner).await.unwrap();
        assert_eq!(&banner, b"SSH-");
    }

    #[tokio::test]
    async fn socks_delegates_name_resolution_and_consumes_bound_address() {
        let (mut client, mut proxy) = duplex(256);
        proxy
            .write_all(&[5, 0, 5, 0, 0, 3, 1, b'x', 0, 22, b'S'])
            .await
            .unwrap();
        socks(&mut client, "dev", 2222, None).await.unwrap();
        let mut request = [0; 32];
        let n = proxy.read(&mut request).await.unwrap();
        assert_eq!(
            &request[..n],
            &[5, 1, 0, 5, 1, 0, 3, 3, b'd', b'e', b'v', 8, 174]
        );
        assert_eq!(client.read_u8().await.unwrap(), b'S');
    }

    #[tokio::test]
    async fn basic_auth_is_a_connect_header() {
        let (mut client, mut proxy) = duplex(256);
        proxy.write_all(b"HTTP/1.1 200 OK\r\n\r\n").await.unwrap();
        http(&mut client, "dev", 22, Some(("user", "p:a")))
            .await
            .unwrap();
        let mut request = [0; 256];
        let n = proxy.read(&mut request).await.unwrap();
        assert_eq!(&request[..n],b"CONNECT dev:22 HTTP/1.1\r\nHost: dev:22\r\nProxy-Authorization: Basic dXNlcjpwOmE=\r\n\r\n");
    }

    #[tokio::test]
    async fn socks_login_precedes_connect_and_cannot_downgrade() {
        let auth = Some(("u", "pw"));
        for (reply, success) in [
            (vec![5, 0], false),
            (vec![5, 2, 1, 1], false),
            (vec![5, 2, 1, 0, 5, 0, 0, 1, 0, 0, 0, 0, 0, 0], true),
        ] {
            let (mut client, mut proxy) = duplex(256);
            proxy.write_all(&reply).await.unwrap();
            assert_eq!(socks(&mut client, "dev", 22, auth).await.is_ok(), success);
            let mut request = [0; 64];
            let n = proxy.read(&mut request).await.unwrap();
            let mut expected = vec![5, 1, 2];
            if reply[1] == 2 {
                expected.extend([1, 1, b'u', 2, b'p', b'w']);
            }
            if success {
                expected.extend([5, 1, 0, 3, 3, b'd', b'e', b'v', 0, 22]);
            }
            assert_eq!(&request[..n], expected);
        }
    }

    #[tokio::test]
    async fn refusal_does_not_start_a_tunnel() {
        let (mut client, mut proxy) = duplex(256);
        proxy
            .write_all(b"HTTP/1.1 407 Authentication Required\r\n\r\n")
            .await
            .unwrap();
        assert!(http(&mut client, "dev", 22, None).await.is_err());
        proxy.write_all(&[5, 2]).await.unwrap();
        assert!(socks(&mut client, "dev", 22, None).await.is_err());
    }
}
