//! The control stream: framed messages in both directions.

use crate::{Error, Result};
use iroh::endpoint::{RecvStream, SendStream};
use sharelink_proto::{Body, Hello, control_len, decode_control, encode_control};

pub struct Control {
    pub tx: SendStream,
    pub rx: RecvStream,
}

impl Control {
    pub async fn send(&mut self, body: Body) -> Result<()> {
        let bytes = encode_control(body)?;
        self.tx.write_all(&bytes).await.map_err(Error::connection)
    }

    /// Reads the next message. A cancellation is returned as an error.
    pub async fn next(&mut self) -> Result<Body> {
        let bytes = read_frame(&mut self.rx).await?;
        match decode_control(&bytes)? {
            Body::Cancel(reason) => Err(Error::Peer(reason.text)),
            body => Ok(body),
        }
    }

    pub async fn send_hello(&mut self) -> Result<()> {
        self.send(Body::Hello(Hello {
            minor: 0,
            features: Vec::new(),
            app_version: env!("CARGO_PKG_VERSION").into(),
        }))
        .await
    }

    pub async fn expect_hello(&mut self) -> Result<Hello> {
        match self.next().await? {
            Body::Hello(hello) => Ok(hello),
            _ => Err(Error::Protocol("expected a hello message")),
        }
    }
}

/// Reads one message without decoding it.
pub async fn read_frame(rx: &mut RecvStream) -> Result<Vec<u8>> {
    let mut prefix = [0; 4];
    rx.read_exact(&mut prefix)
        .await
        .map_err(Error::connection)?;
    let mut bytes = vec![0; control_len(prefix)?];
    rx.read_exact(&mut bytes).await.map_err(Error::connection)?;
    Ok(bytes)
}
