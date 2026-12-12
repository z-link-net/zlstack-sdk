use std::env;
use std::process::ExitCode;
use std::sync::Arc;
use std::time::Duration;

use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::pki_types::{CertificateDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, SignatureScheme};

#[derive(Debug)]
struct NoVerify;

impl ServerCertVerifier for NoVerify {
    fn verify_server_cert(
        &self,
        _end_entity: &CertificateDer<'_>,
        _intermediates: &[CertificateDer<'_>],
        _server_name: &ServerName<'_>,
        _ocsp: &[u8],
        _now: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        Ok(ServerCertVerified::assertion())
    }
    fn verify_tls12_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Ok(HandshakeSignatureValid::assertion())
    }
    fn verify_tls13_signature(
        &self,
        _message: &[u8],
        _cert: &CertificateDer<'_>,
        _dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        Ok(HandshakeSignatureValid::assertion())
    }
    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        vec![
            SignatureScheme::ECDSA_NISTP256_SHA256,
            SignatureScheme::ED25519,
            SignatureScheme::RSA_PSS_SHA256,
            SignatureScheme::RSA_PKCS1_SHA256,
        ]
    }
}

fn tls_config(proto: &str) -> rustls::ClientConfig {
    let mut provider = rustls::crypto::ring::default_provider();
    // Interop: zlwebserver's hybrid X25519MLKEM768 path is not understood by
    // rustls clients. Pin X25519, which the server also prefers.
    provider.kx_groups = vec![rustls::crypto::ring::kx_group::X25519];
    let mut cfg = rustls::ClientConfig::builder_with_provider(Arc::new(provider))
        .with_safe_default_protocol_versions()
        .expect("tls versions")
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(NoVerify))
        .with_no_client_auth();
    cfg.alpn_protocols = vec![if proto == "h2" { b"h2".to_vec() } else { b"http/1.1".to_vec() }];
    cfg
}

#[tokio::main]
async fn main() -> ExitCode {
    let args: Vec<String> = env::args().collect();
    if args.len() < 3 {
        eprintln!("usage: rust_http <h1|h2|h3> <url>");
        return ExitCode::from(2);
    }
    let proto = args[1].as_str();
    let url = args[2].as_str();

    let mut builder = reqwest::Client::builder()
        .danger_accept_invalid_certs(true)
        .timeout(Duration::from_secs(10));
    builder = match proto {
        "h1" => builder.http1_only(),
        "h2" => builder.http2_prior_knowledge(),
        "h3" => builder.http3_prior_knowledge(),
        _ => {
            eprintln!("unknown protocol: {proto}");
            return ExitCode::from(2);
        }
    };
    if proto != "h3" {
        builder = builder.use_preconfigured_tls(tls_config(proto));
    }
    let client = match builder.build() {
        Ok(client) => client,
        Err(err) => {
            eprintln!("client build failed: {err}");
            return ExitCode::FAILURE;
        }
    };
    let started = std::time::Instant::now();
    match client.get(url).send().await {
        Ok(resp) => {
            let status = resp.status().as_u16();
            let version = format!("{:?}", resp.version());
            let body = resp.bytes().await.map(|b| b.len()).unwrap_or(0);
            println!("{status} {version} {} {body}", started.elapsed().as_micros());
            ExitCode::SUCCESS
        }
        Err(err) => {
            eprintln!("request failed: {err:?}");
            ExitCode::FAILURE
        }
    }
}
