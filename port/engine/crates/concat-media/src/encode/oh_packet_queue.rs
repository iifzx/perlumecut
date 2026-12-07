#[derive(Default)]
pub(crate) struct OhPacketQueue {
    queue: std::collections::VecDeque<(Vec<u8>, i64, bool)>,
    codec_config: Option<Vec<u8>>,
    last_out_pts: Option<i64>,
}

impl OhPacketQueue {
    pub(crate) fn push(&mut self, data: Vec<u8>, pts_us: i64, key: bool) {
        if !data.is_empty() {
            self.queue.push_back((data, pts_us, key));
        }
    }

    pub(crate) fn take(&mut self, out: &mut Vec<(Vec<u8>, i64, bool)>) -> usize {
        let mut emitted = false;
        let mut dropped = 0;
        for (data, pts_us, key) in self.queue.drain(..) {
            if self.last_out_pts.is_some_and(|last| pts_us <= last) {
                dropped += 1;
                continue;
            }
            self.last_out_pts = Some(pts_us);
            if !emitted {
                emitted = true;
                if let Some(config) = self.codec_config.take() {
                    let mut with = Vec::with_capacity(config.len() + data.len());
                    with.extend_from_slice(&config);
                    with.extend_from_slice(&data);
                    out.push((with, pts_us, key));
                    continue;
                }
            }
            out.push((data, pts_us, key));
        }
        dropped
    }

    pub(crate) fn add_codec_config(&mut self, bytes: Vec<u8>) {
        if self.codec_config.is_none() && !bytes.is_empty() {
            self.codec_config = Some(bytes);
        }
    }

    pub(crate) fn codec_config(&self) -> Option<&[u8]> {
        self.codec_config.as_deref()
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.queue.is_empty()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_oh_eos_repeating_the_last_pts_is_not_another_frame() {
        let mut queue = OhPacketQueue::default();
        queue.add_codec_config(b"cfg".to_vec());
        for (index, pts) in [0, 33_333, 366_663].into_iter().enumerate() {
            queue.push(vec![index as u8 + 1], pts, index == 0);
        }
        queue.push(b"eos".to_vec(), 366_663, true);
        queue.push(Vec::new(), 0, false);

        let mut out = Vec::new();
        assert_eq!(queue.take(&mut out), 1);
        assert_eq!(
            out,
            vec![
                (b"cfg\x01".to_vec(), 0, true),
                (vec![2], 33_333, false),
                (vec![3], 366_663, false),
            ]
        );
        assert!(queue.is_empty());
        assert_eq!(queue.codec_config(), None);
    }

    #[test]
    fn an_oh_codec_config_waits_for_the_first_emitted_packet() {
        let mut queue = OhPacketQueue::default();
        queue.push(vec![1], 0, true);
        let mut out = Vec::new();
        queue.take(&mut out);

        queue.add_codec_config(vec![9]);
        queue.push(vec![2], 0, true);
        assert_eq!(queue.take(&mut out), 1);
        assert_eq!(out.len(), 1);
        assert_eq!(queue.codec_config(), Some(&[9][..]));

        queue.push(vec![3], 33_333, false);
        queue.take(&mut out);
        assert_eq!(out[1], (vec![9, 3], 33_333, false));
    }
}
