//! Rust Echo Server Demo using native zlstack-sdk
//!
//! Demonstrates:
//! 1. Rust service embedding zlstack-sdk
//! 2. Connecting to zlstackd to register service and bind port (e.g. 8090)
//! 3. Zero-copy receiving with RAII automatic lease release
//! 4. Zero-copy transmission

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use zlstack::{
    zlstack_config_t, zlstack_event_t, Poller, ZlstackEngine, ZLSTACK_EVENT_ACCEPT_READY,
    ZLSTACK_EVENT_CLOSED, ZLSTACK_EVENT_ERROR, ZLSTACK_EVENT_RECV_READY, ZLSTACK_EVENT_RESET,
};

use std::path::Path;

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

fn load_config() -> (u16, u16, Option<String>) {
    let mut port: u16 = 8085;
    let mut workers: u16 = 1;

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
        } else if let Ok(p) = arg.parse::<u16>() {
            port = p;
        }
        i += 1;
    }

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

    let mut loaded_from = None;
    for path_str in candidates {
        if Path::new(&path_str).is_file() {
            if let Ok(content) = std::fs::read_to_string(&path_str) {
                if let Some(p) = parse_json_value(&content, "port").and_then(|s| s.parse().ok()) {
                    port = p;
                }
                if let Some(w) = parse_json_value(&content, "workers").and_then(|s| s.parse().ok()) {
                    workers = w;
                }
                loaded_from = Some(path_str);
                break;
            }
        }
    }

    if let Ok(env_port) = std::env::var("PORT") {
        if let Ok(p) = env_port.parse::<u16>() {
            port = p;
        }
    }

    (port, workers, loaded_from)
}

#[inline]
fn handle_recv(conn: u64, poller: &Poller, total_packets: &mut u64, total_bytes: &mut u64) {
    loop {
        let rx_buf = match ZlstackEngine::recv_zerocopy(conn) {
            Ok(Some(buf)) => buf,
            Ok(None) => break,
            Err(zlstack::sys::ZLSTACK_ERROR_WOULD_BLOCK) => break,
            Err(err) => {
                eprintln!("[zlstack-rs] Receive failed for conn={conn}: rc={err}");
                let _ = poller.del(conn);
                ZlstackEngine::close(conn);
                break;
            }
        };
        if rx_buf.starts_with(b"GET ") || rx_buf.starts_with(b"POST ") {
            let keep_alive = !rx_buf.windows(17).any(|w| w.eq_ignore_ascii_case(b"connection: close"));
            let resp: &[u8] = if keep_alive {
                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 24\r\nConnection: keep-alive\r\n\r\nHello from zlstack-sdk!\n"
            } else {
                b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 24\r\nConnection: close\r\n\r\nHello from zlstack-sdk!\n"
            };
            let _ = ZlstackEngine::send(conn, resp);
            *total_packets += 1;
            *total_bytes += resp.len() as u64;
            drop(rx_buf);
            if *total_packets % 10000 == 0 {
                println!("[zlstack-rs] Processed {} requests", *total_packets);
            }
            if !keep_alive {
                let _ = poller.del(conn);
                ZlstackEngine::close(conn);
                break;
            }
        } else {
            let len = rx_buf.len();
            let _ = ZlstackEngine::send(conn, &rx_buf);
            *total_packets += 1;
            *total_bytes += len as u64;
            drop(rx_buf);
            if *total_packets % 10000 == 0 {
                println!("[zlstack-rs] Echoed {} packets", *total_packets);
            }
        }
    }
}

fn main() {
    let (listen_port, workers, loaded_from) = load_config();

    println!("=====================================================");
    println!("  zlstack-rs Native Zero-Copy Service Demo");
    if let Some(ref path) = loaded_from {
        println!("  Config: Loaded from {}", path);
    } else {
        println!("  Config: Using defaults / CLI / Env");
    }
    println!("  Port: {} | Workers: {} | Safe RAII & Direct IPC", listen_port, workers);
    println!("=====================================================");

    let running = Arc::new(AtomicBool::new(true));
    let r = running.clone();
    ctrlc_like_setup(r);

    let mut config = zlstack_config_t::default();
    config.workers = workers;
    config.port = listen_port;

    let _engine = ZlstackEngine::init(&config).expect("Failed to initialize zlstack engine");
    let poller = Poller::new().expect("Failed to create poller");

    println!(
        "[INFO] Service registered to zlstackd. Listening on port {}...",
        listen_port
    );

    let mut events = vec![
        zlstack_event_t {
            event_type: 0,
            listener_id_lo32: 0,
            conn_id: 0,
            data_len: 0,
            data: std::ptr::null(),
            reserved: [0; 8],
        };
        512
    ];

    let mut total_packets: u64 = 0;
    let mut total_bytes: u64 = 0;

    while running.load(Ordering::Relaxed) {
        match poller.poll(&mut events, 1000) {
            Ok(n) => {
                for i in 0..n {
                    let ev = &events[i];
                    let conn = ev.conn_id;

                    match ev.event_type {
                        ZLSTACK_EVENT_ACCEPT_READY => {
                            if ev.listener_id_lo32 != 0 && conn != 0 {
                                let _ = poller.add(conn, ZLSTACK_EVENT_RECV_READY | ZLSTACK_EVENT_CLOSED | ZLSTACK_EVENT_ERROR);
                                handle_recv(conn, &poller, &mut total_packets, &mut total_bytes);
                            }
                        }
                        ZLSTACK_EVENT_RECV_READY => {
                            handle_recv(conn, &poller, &mut total_packets, &mut total_bytes);
                        }
                        ZLSTACK_EVENT_CLOSED | ZLSTACK_EVENT_ERROR | ZLSTACK_EVENT_RESET => {
                            let _ = poller.del(conn);
                            ZlstackEngine::close(conn);
                        }
                        _ => {}
                    }
                }
            }
            Err(e) => {
                eprintln!("[WARN] Poll error: {}", e);
                break;
            }
        }
    }

    println!(
        "\n[INFO] Rust Service shutdown completed. Processed: {} pkts, {} bytes",
        total_packets, total_bytes
    );
}

fn ctrlc_like_setup(running: Arc<AtomicBool>) {
    unsafe {
        libc::signal(libc::SIGINT, sig_handler as *const () as usize);
        libc::signal(libc::SIGTERM, sig_handler as *const () as usize);
        libc::signal(libc::SIGHUP, libc::SIG_IGN);
        G_RUNNING = Some(running);
    }
}

static mut G_RUNNING: Option<Arc<AtomicBool>> = None;

extern "C" fn sig_handler(_: libc::c_int) {
    unsafe {
        if let Some(ref r) = G_RUNNING {
            r.store(false, Ordering::Relaxed);
        }
    }
}
