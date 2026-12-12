use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use zlstack_tokio::TcpListener;

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    let port: u16 = std::env::args()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .or_else(|| std::env::var("PORT").ok().and_then(|s| s.parse().ok()))
        .unwrap_or(8080);
    println!("=====================================================");
    println!("  zlstack-tokio Native Async Echo Server Demo");
    println!("  Port: {} | Runtime: Tokio Async/Await", port);
    println!("=====================================================");

    let listener = TcpListener::bind(&format!("192.168.2.148:{}", port)).await?;
    println!("[INFO] Listening on {} via zlstack HugePage SHM", listener.local_addr()?);

    let total_reqs = Arc::new(AtomicU64::new(0));

    tokio::select! {
        _ = async {
            loop {
                let (mut socket, _) = match listener.accept().await {
                    Ok(res) => res,
                    Err(e) => {
                        eprintln!("[ERROR] accept failed: {}", e);
                        break;
                    }
                };

                let req_counter = total_reqs.clone();
                tokio::spawn(async move {
                    let mut buf = [0u8; 2048];
                    loop {
                        let n = match socket.read(&mut buf).await {
                            Ok(0) => break, // EOF
                            Ok(n) => n,
                            Err(_) => break,
                        };

                        let keep_alive = !buf[..n].windows(17).any(|w| w.eq_ignore_ascii_case(b"connection: close"));
                        let resp = if keep_alive {
                            b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 28\r\nConnection: keep-alive\r\n\r\nHello from zlstack (Tokio)!\n".as_slice()
                        } else {
                            b"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 28\r\nConnection: close\r\n\r\nHello from zlstack (Tokio)!\n".as_slice()
                        };

                        if socket.write_all(resp).await.is_err() {
                            break;
                        }

                        let count = req_counter.fetch_add(1, Ordering::Relaxed) + 1;
                        if count % 10000 == 0 {
                            println!("[STATS] Processed {} async requests", count);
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

    Ok(())
}
