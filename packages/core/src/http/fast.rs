use uuid::Uuid;

/// Version 1 is an opt-in extension of the v2 HTTP transport. The result
/// travels in the opaque session id, so no additional discovery or round trip
/// is needed. A stock sender or receiver always gets a plain v2 transfer.
pub(crate) const OFFER: &str = "1;128";
pub(crate) const MAX_PARALLEL: usize = 128;
pub(crate) const STRIPE_BYTES: usize = 256 * 1024;

pub(crate) fn negotiate(offer: Option<&str>, count: usize, first_size: u64) -> (String, usize) {
    let id = Uuid::new_v4();
    let limit = offer
        .and_then(|s| s.strip_prefix("1;"))
        .and_then(|s| s.parse::<usize>().ok())
        .filter(|&n| n >= 2)
        .map(|n| n.min(MAX_PARALLEL));
    let Some(limit) = limit else {
        return (id.to_string(), 0);
    };
    let stripes = if count == 1 && first_size >= 32 * 1024 * 1024 {
        limit.min(if first_size < 128 * 1024 * 1024 { 4 } else { 8 })
    } else {
        1
    };
    let cap = limit.min(count.max(stripes));
    if cap < 2 {
        return (id.to_string(), 0);
    }
    (format!("lsf1-{cap}-{stripes}-{id}"), cap)
}

pub(crate) fn lanes(id: &str) -> usize {
    let Some(spec) = id.strip_prefix("lsf1-") else {
        return 1;
    };
    let mut parts = spec.splitn(3, '-');
    let parse = |part: Option<&str>| part.and_then(|s| s.parse::<usize>().ok()).unwrap_or(0);
    let limit = parse(parts.next());
    let stripes = parse(parts.next());
    if !(2..=8).contains(&stripes)
        || limit != stripes
        || !parts.next().is_some_and(|s| Uuid::parse_str(s).is_ok())
    {
        return 1;
    }
    stripes
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn negotiated_caps_do_not_multiply() {
        for n in [2, 4, 6, 8, 12, 16, 32, 64, 128, 256] {
            let offer = format!("1;{n}");
            let (id, cap) = negotiate(Some(&offer), 512, u64::MAX);
            assert_eq!(cap, n.min(128));
            assert_eq!(lanes(&id), 1);
            let (id, cap) = negotiate(Some(&offer), 1, 128 * 1024 * 1024);
            assert_eq!(lanes(&id), n.min(8));
            assert_eq!(cap, lanes(&id));
        }
        assert_eq!(lanes(&negotiate(Some(OFFER), 1, 32 * 1024 * 1024).0), 4);
        assert_eq!(lanes(&negotiate(Some(OFFER), 1, 32 * 1024 * 1024 - 1).0), 1);
        for offer in [None, Some("2;32"), Some("1;0"), Some("garbage")] {
            let (id, n) = negotiate(offer, 32, u64::MAX);
            assert!(Uuid::parse_str(&id).is_ok());
            assert_eq!(n, 0);
        }
        assert_eq!(lanes("lsf1-128-128-bad"), 1);
    }
}
