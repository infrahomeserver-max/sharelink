//! Finds the QR code of a pairing link in a picture from the camera. Keeps
//! nothing. See `docs/SPEC.md`, section 5.3.

use rqrr::PreparedImage;
use sharelink_net::Invite;

/// Far more than reading a code needs.
const MAX_SIDE: usize = 2000;

/// What a picture shows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Scanned {
    Nothing,
    /// A QR code, but not one of Sharelink.
    OtherCode,
    /// A pairing link, for `Engine::pair_with_link`.
    Link(String),
}

/// `grey` has one byte for each pixel, row by row. 0 is black.
pub fn read_code(grey: &[u8], width: usize, height: usize) -> Scanned {
    let fits = |side| (1..=MAX_SIDE).contains(&side);
    if !fits(width) || !fits(height) || grey.len() != width * height {
        return Scanned::Nothing;
    }
    // Anyone can hold anything in front of the camera, and the library ends
    // with a panic if it finds itself in an impossible state.
    let codes = std::panic::catch_unwind(|| codes(grey, width, height));
    let codes = codes.unwrap_or_default();
    if codes.is_empty() {
        return Scanned::Nothing;
    }
    let link = codes.into_iter().find(|c| c.parse::<Invite>().is_ok());
    link.map_or(Scanned::OtherCode, Scanned::Link)
}

fn codes(grey: &[u8], width: usize, height: usize) -> Vec<String> {
    let pixel = |x, y| grey[y * width + x];
    let mut picture = PreparedImage::prepare_from_greyscale(width, height, pixel);
    let grids = picture.detect_grids();
    let texts = grids.iter().filter_map(|grid| grid.decode().ok());
    texts.map(|(_, text)| text).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The text "rqrr". That real pairing codes are read is tested in
    /// `app/test/bridge_test.dart`, since the app draws them.
    const OTHER: [&str; 21] = [
        "#######   #   #######",
        "#     # ###   #     #",
        "# ### #  # ## # ### #",
        "# ### #     # # ### #",
        "# ### # ## ## # ### #",
        "#     #  ###  #     #",
        "####### # # # #######",
        "          #          ",
        "# # # #     #   #  # ",
        "#  ##      # # # #  #",
        " # ## ## ### ### ####",
        "##   #  ###### ##  ##",
        "  # ### #  # ### #  #",
        "        ###   #  #  #",
        "#######  ## #   #  ##",
        "#     #  ##   #    # ",
        "# ### # #   # # ## ##",
        "# ### #  # # # # # # ",
        "# ### # ## # ###    #",
        "#     #   #### ### # ",
        "####### #  # ###  ###",
    ];

    fn picture_of(code: &[&str], scale: usize) -> (Vec<u8>, usize) {
        let side = (code.len() + 8) * scale;
        let dark = |x: usize, y: usize| {
            let cell = |at: usize| (at / scale).checked_sub(4);
            let row = cell(y).and_then(|y| code.get(y));
            let found = row.zip(cell(x)).and_then(|(r, x)| r.as_bytes().get(x));
            found == Some(&b'#')
        };
        let pixels = (0..side * side).map(|i| if dark(i % side, i / side) { 20 } else { 230 });
        (pixels.collect(), side)
    }

    #[test]
    fn another_code_is_not_taken_for_a_link() {
        let (picture, side) = picture_of(&OTHER, 6);
        assert_eq!(read_code(&picture, side, side), Scanned::OtherCode);
    }

    #[test]
    fn wrong_sizes_are_refused() {
        let (picture, side) = picture_of(&OTHER, 6);
        for (width, height) in [
            (0, 0),
            (0, side),
            (side, 0),
            (side, side - 1),
            (side + 1, side),
            (usize::MAX, 2),
            (side * side, 1),
        ] {
            assert_eq!(read_code(&picture, width, height), Scanned::Nothing);
        }
        assert_eq!(read_code(&[], 0, 0), Scanned::Nothing);
        let long = vec![0; MAX_SIDE + 1];
        assert_eq!(read_code(&long, MAX_SIDE + 1, 1), Scanned::Nothing);
    }

    #[test]
    fn strange_pictures_are_no_code() {
        for side in [1, 2, 7, 64] {
            for shade in [0, 128, 255] {
                let plain = vec![shade; side * side];
                assert_eq!(read_code(&plain, side, side), Scanned::Nothing);
            }
        }
    }

    /// Whatever the camera sees, the app goes on.
    #[test]
    fn damaged_codes_and_noise_do_no_harm() {
        let mut seed = 1_u32;
        let mut random = || {
            // xorshift, which is enough for test pictures.
            seed ^= seed << 13;
            seed ^= seed >> 17;
            seed ^= seed << 5;
            seed
        };
        let (good, side) = picture_of(&OTHER, 4);
        for run in 0..300 {
            let mut picture = good.clone();
            for _ in 0..run * 10 {
                let at = random() as usize % picture.len();
                picture[at] = random() as u8;
            }
            let read = read_code(&picture, side, side);
            assert!(!matches!(read, Scanned::Link(_)));
        }
    }
}
