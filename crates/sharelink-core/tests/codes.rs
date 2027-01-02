//! Reads the QR code of the README and the release pages with the same library that reads pairing
//! codes. That the app and the picture have exactly this code is tested in `app/test/get_test.dart`.

use rqrr::PreparedImage;

/// One line for each row, `#` for dark. Made by `scripts/readme-images.sh`.
const CODE: &str = include_str!("../../../docs/images/qr-android.txt");
const ADDRESS: &str = "https://github.com/infrahomeserver-max/sharelink/releases/latest/download/sharelink-android.apk";

#[test]
fn the_download_code_has_exactly_the_address() {
    const SCALE: usize = 4;
    const MARGIN: usize = 4;
    let rows: Vec<&[u8]> = CODE.lines().map(str::as_bytes).collect();
    let side = (rows.len() + 2 * MARGIN) * SCALE;
    let mut picture = PreparedImage::prepare_from_greyscale(side, side, |x, y| {
        let cell = |at: usize| (at / SCALE).checked_sub(MARGIN);
        let row = cell(y).and_then(|y| rows.get(y));
        let found = row.zip(cell(x)).and_then(|(row, x)| row.get(x));
        if found == Some(&b'#') { 0 } else { 255 }
    });
    let grids = picture.detect_grids();
    assert_eq!(grids.len(), 1);
    let (_, text) = grids[0].decode().expect("the code can be read");
    assert_eq!(text, ADDRESS);
}
