use std::fs::File;
use std::io::BufReader;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio_rustls::rustls::pki_types::{CertificateDer, PrivateKeyDer};
use tokio_rustls::rustls::ServerConfig;
use tokio_rustls::TlsAcceptor;
use zlstack_tokio::TcpListener;

#[derive(Debug, Clone)]
pub struct TlsConfig {
    pub enabled: bool,
    pub cert_file: String,
    pub key_file: String,
}

#[derive(Debug, Clone)]
pub struct ServerConfigData {
    pub port: u16,
    pub udp_port: u16,
    pub workers: u16,
    pub tls: TlsConfig,
}

impl Default for ServerConfigData {
    fn default() -> Self {
        Self {
            port: 8443,
            udp_port: 9000,
            workers: 1,
            tls: TlsConfig {
                enabled: true,
                cert_file: "certs/server.crt".to_string(),
                key_file: "certs/server.key".to_string(),
            },
        }
    }
}

/// Zero-dependency lightweight JSON value extractor
fn parse_json_value<'a>(json: &'a str, key: &str) -> Option<&'a str> {
    let pattern = format!("\"{}\"", key);
    let key_pos = json.find(&pattern)?;
    let rest = &json[key_pos + pattern.len()..];
    let colon_pos = rest.find(':')?;
    let val_str = rest[colon_pos + 1..].trim_start();

    if val_str.starts_with('"') {
        let inner = &val_str[1..];
        let end_quote = inner.find('"')?;
        Some(&inner[..end_quote])
    } else {
        let end_pos = val_str
            .find(|c: char| c == ',' || c == '}' || c.is_whitespace())
            .unwrap_or(val_str.len());
        Some(val_str[..end_pos].trim())
    }
}

fn load_config() -> (ServerConfigData, Option<String>) {
    let mut cfg = ServerConfigData::default();

    // 1. Check command line arguments
    let mut custom_config_path = None;
    let args: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i < args.len() {
        let arg = &args[i];
        if (arg == "-c" || arg == "--config") && i + 1 < args.len() {
            custom_config_path = Some(args[i + 1].clone());
            i += 1;
        } else if arg.ends_with(".json") {
            custom_config_path = Some(arg.clone());
        } else if let Ok(port) = arg.parse::<u16>() {
            cfg.port = port;
        }
        i += 1;
    }

    // 2. Candidate paths for config.json
    let mut candidates = Vec::new();
    if let Some(ref p) = custom_config_path {
        candidates.push(p.clone());
    }
    if let Ok(env_path) = std::env::var("CONFIG_FILE") {
        candidates.push(env_path);
    }
    candidates.push("config.json".to_string());
    candidates.push("../config.json".to_string());
    candidates.push("../../config.json".to_string());
    candidates.push("../../../config.json".to_string());
    candidates.push("../../../../config.json".to_string());

    let mut loaded_from = None;
    for path_str in candidates {
        if Path::new(&path_str).is_file() {
            if let Ok(content) = std::fs::read_to_string(&path_str) {
                if let Some(p) = parse_json_value(&content, "port").and_then(|s| s.parse().ok()) {
                    cfg.port = p;
                }
                if let Some(up) = parse_json_value(&content, "udp_port").and_then(|s| s.parse().ok()) {
                    cfg.udp_port = up;
                }
                if let Some(w) = parse_json_value(&content, "workers").and_then(|s| s.parse().ok()) {
                    cfg.workers = w;
                }
                if let Some(en) = parse_json_value(&content, "enabled") {
                    cfg.tls.enabled = en == "true" || en == "1";
                }
                if let Some(cert) = parse_json_value(&content, "cert_file") {
                    cfg.tls.cert_file = cert.to_string();
                }
                if let Some(key) = parse_json_value(&content, "key_file") {
                    cfg.tls.key_file = key.to_string();
                }
                loaded_from = Some(path_str);
                break;
            }
        }
    }

    // 3. Environment variables take highest precedence
    if let Ok(env_port) = std::env::var("PORT") {
        if let Ok(p) = env_port.parse::<u16>() {
            cfg.port = p;
        }
    }
    if let Ok(env_tls) = std::env::var("TLS_ENABLED") {
        cfg.tls.enabled = env_tls == "true" || env_tls == "1";
    }
    if let Ok(env_cert) = std::env::var("CERT_FILE") {
        cfg.tls.cert_file = env_cert;
    }
    if let Ok(env_key) = std::env::var("KEY_FILE") {
        cfg.tls.key_file = env_key;
    }

    (cfg, loaded_from)
}

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let (cfg, loaded_from) = load_config();

    println!("=====================================================");
    println!("  zlstack Rust Native HTTP/HTTPS Server (tokio)");
    if let Some(ref path) = loaded_from {
        println!("  Config: Loaded from {}", path);
    } else {
        println!("  Config: Using defaults / CLI / Env");
    }
    println!("  Port: {} | TLS Enabled: {}", cfg.port, cfg.tls.enabled);
    if cfg.tls.enabled {
        println!("  Cert: {}", cfg.tls.cert_file);
        println!("  Key:  {}", cfg.tls.key_file);
    }
    println!("=====================================================");

    let total_reqs = Arc::new(AtomicU64::new(0));
    let listener = TcpListener::bind(&format!("192.168.2.148:{}", cfg.port)).await?;
    println!("[INFO] Listening on {} via zlstack HugePage SHM", listener.local_addr()?);

    if cfg.tls.enabled {
        // --- TLS / HTTPS Mode ---
        let _ = tokio_rustls::rustls::crypto::ring::default_provider().install_default();

        let cert_file = File::open(&cfg.tls.cert_file)?;
        let mut cert_reader = BufReader::new(cert_file);
        let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_reader)
            .collect::<Result<Vec<_>, _>>()?;

        let key_file = File::open(&cfg.tls.key_file)?;
        let mut key_reader = BufReader::new(key_file);
        let key: PrivateKeyDer<'static> = rustls_pemfile::private_key(&mut key_reader)?
            .ok_or("No private key found in key file")?;

        let mut server_config = ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(certs, key)?;
        server_config.alpn_protocols = vec![b"h2".to_vec(), b"http/1.1".to_vec()];

        let acceptor = TlsAcceptor::from(Arc::new(server_config));

        tokio::select! {
            _ = async {
                loop {
                    let (stream, _) = match listener.accept().await {
                        Ok(res) => res,
                        Err(e) => {
                            eprintln!("[ERROR] accept failed: {}", e);
                            break;
                        }
                    };

                    let acceptor = acceptor.clone();
                    let req_counter = total_reqs.clone();

                    tokio::spawn(async move {
                        let mut tls_stream = match acceptor.accept(stream).await {
                            Ok(s) => s,
                            Err(e) => {
                                eprintln!("[DEBUG] TLS accept failed: {}", e);
                                return;
                            }
                        };

                        let is_h2 = tls_stream.get_ref().1.alpn_protocol() == Some(b"h2");

                        if is_h2 {
                            let mut h2_conn = match h2::server::Builder::new().handshake(tls_stream).await {
                                Ok(h) => h,
                                Err(e) => {
                                    eprintln!("[DEBUG] H2 handshake error: {}", e);
                                    return;
                                }
                            };

                            while let Some(result) = h2_conn.accept().await {
                                let (req, mut respond) = match result {
                                    Ok(pair) => pair,
                                    Err(_) => break,
                                };

                                let counter = req_counter.clone();
                                tokio::spawn(async move {
                                    let mut body = req.into_body();
                                    while let Some(chunk) = body.data().await {
                                        if let Ok(chunk) = chunk {
                                            let _ = body.flow_control().release_capacity(chunk.len());
                                        } else {
                                            break;
                                        }
                                    }

                                    let resp = http::Response::builder()
                                        .status(http::StatusCode::OK)
                                        .header("content-type", "text/plain")
                                        .header("content-length", "33")
                                        .body(())
                                        .unwrap();

                                    let mut send_stream = match respond.send_response(resp, false) {
                                        Ok(s) => s,
                                        Err(_) => return,
                                    };

                                    let data = bytes::Bytes::from_static(b"Hello from zlstack (Rust HTTPS)!\n");
                                    let _ = send_stream.send_data(data, true);

                                    let count = counter.fetch_add(1, Ordering::Relaxed) + 1;
                                    if count % 10000 == 0 {
                                        println!("[STATS] Processed {} HTTP/2 requests", count);
                                    }
                                });
                            }
                        } else {
                            let mut buf = [0u8; 4096];
                            loop {
                                let n = match tls_stream.read(&mut buf).await {
                                    Ok(0) => break,
                                    Ok(n) => n,
                                    Err(_) => break,
                                };

                                let keep_alive = !buf[..n].windows(17).any(|w| w.eq_ignore_ascii_case(b"connection: close"));
                                let resp = if keep_alive {
                                    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 33\r\nConnection: keep-alive\r\n\r\nHello from zlstack (Rust HTTPS)!\n".as_slice()
                                } else {
                                    b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 33\r\nConnection: close\r\n\r\nHello from zlstack (Rust HTTPS)!\n".as_slice()
                                };

                                if tls_stream.write_all(resp).await.is_err() {
                                    break;
                                }
                                let _ = tls_stream.flush().await;

                                let count = req_counter.fetch_add(1, Ordering::Relaxed) + 1;
                                if count % 10000 == 0 {
                                    println!("[STATS] Processed {} HTTPS requests", count);
                                }

                                if !keep_alive {
                                    break;
                                }
                            }
                        }
                    });
                }
            } => {},
            _ = tokio::signal::ctrl_c() => {
                println!("\n[INFO] Received shutdown signal, exiting...");
            }
        }
    } else {
        // --- Plaintext HTTP/1.1 Mode ---
        tokio::select! {
            _ = async {
                loop {
                    let (mut stream, _) = match listener.accept().await {
                        Ok(res) => res,
                        Err(e) => {
                            eprintln!("[ERROR] accept failed: {}", e);
                            break;
                        }
                    };

                    let req_counter = total_reqs.clone();

                    tokio::spawn(async move {
                        let mut buf = [0u8; 4096];
                        loop {
                            let n = match stream.read(&mut buf).await {
                                Ok(0) => break,
                                Ok(n) => n,
                                Err(_) => break,
                            };

                            let keep_alive = !buf[..n].windows(17).any(|w| w.eq_ignore_ascii_case(b"connection: close"));
                            let resp = if keep_alive {
                                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 32\r\nConnection: keep-alive\r\n\r\nHello from zlstack (Rust Plain)!\n".as_slice()
                            } else {
                                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 32\r\nConnection: close\r\n\r\nHello from zlstack (Rust Plain)!\n".as_slice()
                            };

                            if stream.write_all(resp).await.is_err() {
                                break;
                            }
                            let _ = stream.flush().await;

                            let count = req_counter.fetch_add(1, Ordering::Relaxed) + 1;
                            if count % 10000 == 0 {
                                println!("[STATS] Processed {} Plaintext HTTP requests", count);
                            }

                            if !keep_alive {
                                break;
                            }
                        }
                    });
                }
            } => {},
            _ = tokio::signal::ctrl_c() => {
                println!("\n[INFO] Received shutdown signal, exiting...");
            }
        }
    }

    Ok(())
}
