use std::fs::File;
use std::io::BufReader;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::Duration;

use bytes::Bytes;
use http::{header, Response, StatusCode};
use serde::{Deserialize, Serialize};
use tokio_rustls::rustls::pki_types::{CertificateDer, PrivateKeyDer};
use tokio_rustls::rustls::ServerConfig as RustlsServerConfig;
use zlstack_tokio::ZlstackUdpSocket;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TlsConfig {
    #[serde(default = "default_true")]
    pub enabled: bool,
    #[serde(default = "default_cert_file")]
    pub cert_file: String,
    #[serde(default = "default_key_file")]
    pub key_file: String,
}

fn default_true() -> bool {
    true
}

fn default_cert_file() -> String {
    "certs/server.crt".to_string()
}

fn default_key_file() -> String {
    "certs/server.key".to_string()
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ServerConfigData {
    #[serde(default = "default_port")]
    pub port: u16,
    #[serde(default = "default_udp_port")]
    pub udp_port: u16,
    #[serde(default = "default_workers")]
    pub workers: u16,
    #[serde(default)]
    pub tls: TlsConfig,
}

fn default_port() -> u16 {
    8445
}

fn default_udp_port() -> u16 {
    9445
}

fn default_workers() -> u16 {
    1
}

impl Default for ServerConfigData {
    fn default() -> Self {
        Self {
            port: default_port(),
            udp_port: default_udp_port(),
            workers: default_workers(),
            tls: TlsConfig {
                enabled: default_true(),
                cert_file: default_cert_file(),
                key_file: default_key_file(),
            },
        }
    }
}

impl Default for TlsConfig {
    fn default() -> Self {
        Self {
            enabled: default_true(),
            cert_file: default_cert_file(),
            key_file: default_key_file(),
        }
    }
}

fn load_config() -> (ServerConfigData, Option<String>) {
    let mut cfg = ServerConfigData::default();

    // 1. Check CLI args
    let mut custom_config_path = None;
    let args: Vec<String> = std::env::args().collect();
    let mut i = 1;
    while i < args.len() {
        let arg = &args[i];
        if (arg == "-c" || arg == "--config") && i + 1 < args.len() {
            custom_config_path = Some(args[i + 1].clone());
            i += 1;
        } else if (arg == "-p" || arg == "--port" || arg == "--udp-port") && i + 1 < args.len() {
            if let Ok(p) = args[i + 1].parse::<u16>() {
                cfg.udp_port = p;
                cfg.port = p;
            }
            i += 1;
        } else if arg.ends_with(".json") {
            custom_config_path = Some(arg.clone());
        } else if let Ok(port) = arg.parse::<u16>() {
            cfg.udp_port = port;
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
                if let Ok(parsed) = serde_json::from_str::<ServerConfigData>(&content) {
                    cfg = parsed;
                    loaded_from = Some(path_str);
                    break;
                }
            }
        }
    }

    // 3. Environment variables take highest precedence
    if let Ok(env_udp_port) = std::env::var("UDP_PORT") {
        if let Ok(p) = env_udp_port.parse::<u16>() {
            cfg.udp_port = p;
        }
    } else if let Ok(env_port) = std::env::var("PORT") {
        if let Ok(p) = env_port.parse::<u16>() {
            cfg.udp_port = p;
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
    println!("  zlstack Rust Native Quinn HTTP/3 Server (tokio)");
    if let Some(ref path) = loaded_from {
        println!("  Config: Loaded from {}", path);
    } else {
        println!("  Config: Using defaults / CLI / Env");
    }
    println!("  UDP Port: {} | TLS Enabled: {}", cfg.udp_port, cfg.tls.enabled);
    if cfg.tls.enabled {
        println!("  Cert: {}", cfg.tls.cert_file);
        println!("  Key:  {}", cfg.tls.key_file);
    }
    println!("=====================================================");

    // Install crypto provider for rustls
    let _ = tokio_rustls::rustls::crypto::ring::default_provider().install_default();

    // 1. Load TLS Certificate and Key
    let cert_file = File::open(&cfg.tls.cert_file)
        .map_err(|e| format!("failed to open cert {}: {}", cfg.tls.cert_file, e))?;
    let mut cert_reader = BufReader::new(cert_file);
    let certs: Vec<CertificateDer<'static>> = rustls_pemfile::certs(&mut cert_reader)
        .collect::<Result<Vec<_>, _>>()?;

    let key_file = File::open(&cfg.tls.key_file)
        .map_err(|e| format!("failed to open key {}: {}", cfg.tls.key_file, e))?;
    let mut key_reader = BufReader::new(key_file);
    let key: PrivateKeyDer<'static> = rustls_pemfile::private_key(&mut key_reader)?
        .ok_or("No private key found in key file")?;

    // 2. Configure rustls for HTTP/3 ALPN
    let mut tls_server_config = RustlsServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(certs, key)?;
    tls_server_config.alpn_protocols = vec![b"h3".to_vec(), b"h3-29".to_vec()];

    // 3. Configure Quinn Server
    let quic_crypto = quinn::crypto::rustls::QuicServerConfig::try_from(tls_server_config)?;
    let mut server_config = quinn::ServerConfig::with_crypto(Arc::new(quic_crypto));

    let mut transport = quinn::TransportConfig::default();
    transport.max_concurrent_bidi_streams(10_000u32.into());
    transport.max_concurrent_uni_streams(10_000u32.into());
    transport.max_idle_timeout(Some(Duration::from_secs(10).try_into()?));
    server_config.transport_config(Arc::new(transport));

    // 4. Bind zlstack userspace UDP socket & build Endpoint
    let port = cfg.udp_port;
    let socket = ZlstackUdpSocket::bind(port)?;
    println!("[INFO] Listening on UDP :{} (HTTP/3) via zlstack HugePage SHM", port);

    let endpoint = quinn::Endpoint::new_with_abstract_socket(
        quinn::EndpointConfig::default(),
        Some(server_config),
        socket,
        Arc::new(quinn::TokioRuntime),
    )?;

    let total_reqs = Arc::new(AtomicU64::new(0));

    // Periodic stats logger
    let stats_counter = total_reqs.clone();
    tokio::spawn(async move {
        let mut last_cnt = 0u64;
        loop {
            tokio::time::sleep(Duration::from_secs(10)).await;
            let cur = stats_counter.load(Ordering::Relaxed);
            let delta = cur - last_cnt;
            last_cnt = cur;
            if cur > 0 || delta > 0 {
                println!(
                    "[STATS] H3 Reqs: {} total (+{} in 10s, {:.1} req/s)",
                    cur,
                    delta,
                    delta as f64 / 10.0
                );
            }
        }
    });

    println!("[INFO] Rust Quinn HTTP/3 server is ready to accept requests");

    // 5. Accept incoming QUIC connections
    while let Some(incoming) = endpoint.accept().await {
        let req_counter = total_reqs.clone();
        tokio::spawn(async move {
            let conn = match incoming.await {
                Ok(c) => c,
                Err(_) => return,
            };

            let h3_conn = h3_quinn::Connection::new(conn);
            let mut server = match h3::server::Connection::new(h3_conn).await {
                Ok(s) => s,
                Err(_) => return,
            };

            loop {
                match server.accept().await {
                    Ok(Some(resolver)) => {
                        let counter = req_counter.clone();
                        tokio::spawn(async move {
                            let (_req, mut stream) = match resolver.resolve_request().await {
                                Ok(pair) => pair,
                                Err(_) => return,
                            };

                            let body_str = "Hello from zlstack Rust Quinn HTTP/3 userspace UDP!\n";
                            let response = Response::builder()
                                .status(StatusCode::OK)
                                .header(header::CONTENT_TYPE, "text/plain; charset=utf-8")
                                .header(header::SERVER, "zlstack-rust-quinn")
                                .header(header::CONTENT_LENGTH, body_str.len().to_string())
                                .body(())
                                .unwrap();

                            if stream.send_response(response).await.is_err() {
                                return;
                            }
                            if stream
                                .send_data(Bytes::from_static(body_str.as_bytes()))
                                .await
                                .is_err()
                            {
                                return;
                            }
                            let _ = stream.finish().await;
                            counter.fetch_add(1, Ordering::Relaxed);
                        });
                    }
                    Ok(None) => break,
                    Err(_) => break,
                }
            }
        });
    }

    Ok(())
}
