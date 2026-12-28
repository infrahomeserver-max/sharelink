//! The control stream: framed messages in both directions.

use crate::about::{self, About, Features};
use crate::{Error, Node, Result};
use iroh::endpoint::{RecvStream, SendStream};
use sharelink_proto::{Body, control_len, decode_control, encode_control};

pub struct Control {
    pub tx: SendStream,
    pub rx: RecvStream,
}

impl Control {
    pub async fn send(&mut self, body: Body) -> Result<()> {
        write(&mut self.tx, body).await
    }

    pub async fn next(&mut self) -> Result<Body> {
        read(&mut self.rx).await
    }

    pub async fn send_hello(&mut self, me: &Node) -> Result<()> {
        self.send(Body::Hello(about::hello(&me.name()))).await
    }

    /// Returns what the other device says about itself, and what it understands.
    pub async fn expect_hello(&mut self) -> Result<(About, Features)> {
        match self.next().await? {
            Body::Hello(hello) => Ok((About::from_peer(&hello), Features::from_peer(&hello))),
            Body::Removed(_) => Err(Error::Removed),
            Body::Continue(asked) => {
                let id = <[u8; 16]>::try_from(asked.transfer_id);
                Err(id.map_or(Error::Protocol("transfer ID length"), Error::Asked))
            }
            _ => Err(Error::Protocol("expected a hello message")),
        }
    }
}

/// Dropping this before it ends can leave half a message behind.
pub async fn write(tx: &mut SendStream, body: Body) -> Result<()> {
    let bytes = encode_control(body)?;
    tx.write_all(&bytes).await.map_err(Error::connection)
}

/// Reads the next message. A cancellation is returned as an error. Dropping
/// this before it ends can lose half a message.
pub async fn read(rx: &mut RecvStream) -> Result<Body> {
    let bytes = read_frame(rx).await?;
    match decode_control(&bytes)? {
        Body::Cancel(reason) => Err(Error::Peer(reason.text)),
        body => Ok(body),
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
