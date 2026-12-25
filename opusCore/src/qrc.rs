//! QQ Music QRC lyric parser (already decrypted to plaintext).
//!
//! QRC format: `[lineStart,lineDur]` then text chunks each followed by its
//! `(wordStart,wordDur)` tag (absolute ms from song start). Optional outer XML
//! `<Lyric_1 LyricContent="...">` wrapper is unwrapped and entity-decoded.

use std::sync::OnceLock;

use regex::Regex;

use crate::http::decode_entities;
use crate::model::LyricWord;

#[derive(Debug, Clone)]
pub struct QrcTimedLine {
    pub start_ms: i64,
    pub end_ms: i64,
    pub text: String,
    pub words: Vec<LyricWord>,
    pub is_bg: bool,
}

fn tag_regex() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\((\d+),(\d+)\)").unwrap())
}

fn strip_angle_tags(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut depth = 0usize;
    for ch in s.chars() {
        match ch {
            '<' => depth += 1,
            '>' if depth > 0 => depth -= 1,
            _ if depth == 0 => out.push(ch),
            _ => {}
        }
    }
    out
}

/// Unwrap `<Lyric_1 LyricContent="...">` and decode XML entities if wrapped.
pub fn unwrap_qrc_content(raw: &str) -> String {
    if let Some(pos) = raw.find("LyricContent") {
        let after_key = &raw[pos + "LyricContent".len()..];
        if let Some(q1_rel) = after_key.find('"') {
            let value_start = pos + "LyricContent".len() + q1_rel + 1;
            if let Some(q2_rel) = raw[value_start..].find('"') {
                let inner = &raw[value_start..value_start + q2_rel];
                return decode_entities(inner);
            }
        }
    }
    raw.trim().to_string()
}

pub fn parse_qrc(raw: &str) -> Vec<QrcTimedLine> {
    let plain = unwrap_qrc_content(raw);
    let re = tag_regex();
    let mut out: Vec<QrcTimedLine> = Vec::new();

    for raw_line in plain.lines() {
        let line = raw_line.trim_matches(|c: char| c == '\u{feff}' || c == '\r');
        if !line.starts_with('[') {
            continue;
        }
        let Some(h_end) = line.find(']') else { continue };
        let header = &line[1..h_end];
        let Some((s_raw, d_raw)) = header.split_once(',') else { continue };
        let (Ok(start_ms), Ok(dur_ms)) = (s_raw.trim().parse::<i64>(), d_raw.trim().parse::<i64>()) else {
            continue;
        };
        if start_ms < 0 || dur_ms < 0 {
            continue;
        }

        let body = line[h_end + 1..].trim();
        if body.is_empty() {
            continue;
        }
        let caps: Vec<_> = re.captures_iter(body).collect();
        let mut words: Vec<LyricWord> = Vec::new();
        let mut prev_end = 0usize;
        for cap in &caps {
            let m = cap.get(0).unwrap();
            let text_slice = &body[prev_end..m.start()];
            prev_end = m.end();
            let cleaned = strip_angle_tags(text_slice);
            if cleaned.is_empty() {
                continue;
            }
            let ws: i64 = cap[1].parse().unwrap_or(start_ms);
            let wd: i64 = cap[2].parse().unwrap_or(0);
            if ws < 0 {
                continue;
            }
            words.push(LyricWord {
                start_ms: ws,
                end_ms: ws.saturating_add(wd.max(0)),
                text: cleaned,
            });
        }
        if words.is_empty() {
            continue;
        }

        // Bracket-wrapped lines denote background vocals (AMLL parseQrc convention).
        let first_starts = words.first().map(|w| w.text.trim_start().starts_with('(') || w.text.trim_start().starts_with('（')).unwrap_or(false);
        let last_ends = words.last().map(|w| w.text.trim_end().ends_with(')') || w.text.trim_end().ends_with('）')).unwrap_or(false);
        let is_bg = first_starts && last_ends && words.len() >= 1;
        if is_bg {
            if let Some(first) = words.first_mut() {
                if let Some((byte_idx, _)) = first.text.char_indices().find(|(_, c)| *c == '(' || *c == '（') {
                    if first.text[..byte_idx].trim().is_empty() {
                        first.text.remove(byte_idx);
                    }
                }
            }
            if let Some(last) = words.last_mut() {
                if let Some((byte_idx, _)) = last.text.char_indices().rev().find(|(_, c)| *c == ')' || *c == '）') {
                    if last.text[byte_idx..].chars().skip(1).all(char::is_whitespace) {
                        last.text.remove(byte_idx);
                    }
                }
            }
            words.retain(|w| !w.text.trim().is_empty());
        }
        if words.is_empty() {
            continue;
        }

        let text: String = words.iter().map(|w| w.text.as_str()).collect::<String>().trim().to_string();
        if text.is_empty() {
            continue;
        }
        let end_ms = (start_ms + dur_ms).max(start_ms + 100);
        out.push(QrcTimedLine { start_ms, end_ms, text, words, is_bg });
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_qrc_with_text_before_tags_and_parentheses_lyrics() {
        let clean_xml = r#"<Lyric_1 LyricContent="[0,2250]晴(0,160)天(160,160) (320,160)-(480,160)(640,160)周(800,160)((960,160)Jay(1120,160) Chou(1440,160))(1760,160)" />"#;
        let lines = parse_qrc(clean_xml);
        assert_eq!(lines.len(), 1);
        assert_eq!(lines[0].start_ms, 0);
        assert_eq!(lines[0].words[0].text, "晴");
        assert_eq!(lines[0].words[0].start_ms, 0);
        assert_eq!(lines[0].words[1].text, "天");
        assert!(lines[0].text.contains('(') && lines[0].text.contains("Jay"));
        assert!(!lines[0].is_bg);
    }

    #[test]
    fn unwraps_and_parses_bracketed_bg_line() {
        let raw = "[5000,2000]（轻轻(5000,800)回声(5800,700)）(6500,500)\n[8000,3000]I (8000,500)say (8500,600)hi(9100,800)";
        let lines = parse_qrc(raw);
        assert_eq!(lines.len(), 2);
        assert!(lines[0].is_bg);
        assert_eq!(lines[0].text, "轻轻回声");
        assert_eq!(lines[0].words.len(), 2);
        assert!(!lines[1].is_bg);
        assert_eq!(lines[1].words[1].text, "say ");
    }
}
