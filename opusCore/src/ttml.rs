//! Apple Music / AMLL TTML lyric parser into the shared `LyricLine` model.
//!
//! Preserves syllable/word timings, `x-bg` background vocals (emitted as separate
//! `is_bg` lines right after their parent main line), `x-translation` and
//! `x-roman` sublines (plus iTunesMetadata translations), and `ttm:agent` duet
//! left/right alternation (skipping `group` agents).

use std::collections::HashMap;

use roxmltree::{Node, Document};

use crate::lyrics::is_credit_line;
use crate::model::{LyricLine, LyricWord};

#[derive(Debug)]
pub struct TtmlParsed {
    pub lines: Vec<LyricLine>,
    pub duration_ms: i64,
    pub title: Option<String>,
    pub artist: Option<String>,
}

/// Parse a TTML clock-time or offset-time string into milliseconds.
/// Supports `hh:mm:ss.mmm`, `mm:ss.mmm` (single colon = mm:ss!), `1.5s`, `200ms`, `2m`, `1h`.
pub fn parse_time_ms(raw: &str) -> Option<i64> {
    let s = raw.trim();
    if s.is_empty() {
        return None;
    }
    if s.contains(':') {
        let parts: Vec<&str> = s.split(':').collect();
        return match parts.len() {
            2 => {
                let m: f64 = parts[0].trim().parse().ok()?;
                let sec: f64 = parts[1].trim().parse().ok()?;
                Some(((m * 60.0 + sec) * 1000.0).round() as i64)
            }
            3 => {
                let h: f64 = parts[0].trim().parse().ok()?;
                let m: f64 = parts[1].trim().parse().ok()?;
                let sec: f64 = parts[2].trim().parse().ok()?;
                Some(((h * 3600.0 + m * 60.0 + sec) * 1000.0).round() as i64)
            }
            _ => None,
        };
    }
    if let Some(num) = s.strip_suffix("ms") {
        return num.trim().parse::<f64>().ok().map(|v| v.round() as i64);
    }
    if let Some(num) = s.strip_suffix('s') {
        return num.trim().parse::<f64>().ok().map(|v| (v * 1000.0).round() as i64);
    }
    if let Some(num) = s.strip_suffix('m') {
        return num.trim().parse::<f64>().ok().map(|v| (v * 60_000.0).round() as i64);
    }
    if let Some(num) = s.strip_suffix('h') {
        return num.trim().parse::<f64>().ok().map(|v| (v * 3_600_000.0).round() as i64);
    }
    s.parse::<f64>().ok().map(|v| (v * 1000.0).round() as i64)
}

fn local_attr<'a>(node: Node<'a, 'a>, local_name: &str) -> Option<&'a str> {
    node.attributes().find(|a| a.name() == local_name).map(|a| a.value())
}

fn attr_time(node: Node<'_, '_>, local_name: &str) -> Option<i64> {
    local_attr(node, local_name).and_then(parse_time_ms)
}

fn node_time_range(node: Node<'_, '_>, fallback_start: i64) -> (i64, i64) {
    let start = attr_time(node, "begin").unwrap_or(fallback_start);
    let end = attr_time(node, "end")
        .or_else(|| attr_time(node, "dur").map(|d| start.saturating_add(d)))
        .unwrap_or_else(|| start.saturating_add(200));
    (start, end.max(start + 20))
}

/// Text of a subtree excluding child elements carrying a `ttm:role` marker
/// (`x-bg`, `x-translation`, `x-roman`), preserving spaces inside word spans.
fn visible_text_excluding_roles(node: Node<'_, '_>) -> String {
    let mut out = String::new();
    for child in node.children() {
        if child.is_text() {
            if let Some(t) = child.text() {
                out.push_str(t);
            }
        } else if child.is_element() {
            if local_attr(child, "role").is_some() {
                continue;
            }
            out.push_str(&visible_text_excluding_roles(child));
        }
    }
    out
}

fn role_of<'a>(node: Node<'a, 'a>) -> Option<&'a str> {
    local_attr(node, "role")
}

fn plain_subline_text(node: Node<'_, '_>) -> String {
    // For x-translation / x-roman nodes, read all text descendants (spans inside
    // a translation do not carry their own sub-roles typically, use all text).
    let mut out = String::new();
    for d in node.descendants() {
        if d.is_text() {
            if let Some(t) = d.text() {
                out.push_str(t);
            }
        }
    }
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Parse word `<span>` children inside a span container (used for x-bg too).
fn parse_word_spans(container: Node<'_, '_>, fallback_start: i64, fallback_end: i64) -> Vec<LyricWord> {
    let mut words: Vec<LyricWord> = Vec::new();
    let mut cursor = fallback_start;
    let mut saw_timed = false;
    for child in container.children() {
        if child.is_text() {
            if let Some(t) = child.text() {
                if !t.trim().is_empty() || (t.chars().any(|c| c.is_whitespace()) && !words.is_empty()) {
                    if !words.is_empty() && t.trim().is_empty() {
                        let last = words.last_mut().unwrap();
                        if !last.text.ends_with(char::is_whitespace) {
                            last.text.push_str(t);
                        }
                    } else if t.trim().is_empty() {
                        // Leading whitespace before first timed word: skip.
                    }
                }
            }
            continue;
        }
        if !child.is_element() {
            continue;
        }
        if role_of(child).is_some() {
            continue; // handled separately (translation / roman / nested bg)
        }
        let (s, e) = node_time_range(child, cursor);
        if local_attr(child, "begin").is_some() || local_attr(child, "end").is_some() {
            saw_timed = true;
        }
        let txt = visible_text_excluding_roles(child);
        if txt.is_empty() {
            continue;
        }
        words.push(LyricWord { start_ms: s, end_ms: e, text: txt });
        cursor = e;
    }
    if !saw_timed {
        return Vec::new();
    }
    if let Some(first) = words.first_mut() {
        first.text = first.text.trim_start().to_string();
    }
    if let Some(last) = words.last_mut() {
        last.text = last.text.trim_end().to_string();
    }
    words.retain(|w| !w.text.trim().is_empty() || w.text.contains(char::is_whitespace));
    let _ = fallback_end;
    words
}

pub fn parse_ttml(xml: &str) -> Result<TtmlParsed, String> {
    let doc = Document::parse(xml).map_err(|e| format!("TTML XML 解析失败: {e}"))?;

    let mut duration_ms = doc
        .descendants()
        .find(|n| n.has_tag_name("body"))
        .and_then(|b| local_attr(b, "dur").and_then(parse_time_ms))
        .unwrap_or(0);

    // Agent types (person / group / other) keyed by xml:id.
    let mut agent_types: HashMap<String, String> = HashMap::new();
    for n in doc.descendants().filter(|n| n.has_tag_name("agent")) {
        if let Some(id) = local_attr(n, "id") {
            agent_types.insert(id.to_string(), local_attr(n, "type").unwrap_or("").to_string());
        }
    }

    // iTunesMetadata fallback translations/transliterations indexed by line order.
    let mut itunes_trans: Vec<String> = Vec::new();
    let mut itunes_roman: Vec<String> = Vec::new();
    for tr in doc.descendants().filter(|n| n.tag_name().name() == "translation" && n.parent().map(|p| p.tag_name().name() == "translations").unwrap_or(false)) {
        let txt = tr
            .descendants()
            .filter(|d| d.tag_name().name() == "text")
            .filter_map(|d| d.text())
            .collect::<Vec<_>>()
            .join("");
        itunes_trans.push(txt.split_whitespace().collect::<Vec<_>>().join(" "));
    }
    for tr in doc.descendants().filter(|n| n.tag_name().name() == "transliteration" && n.parent().map(|p| p.tag_name().name() == "transliterations").unwrap_or(false)) {
        let txt = tr
            .descendants()
            .filter(|d| d.tag_name().name() == "text")
            .filter_map(|d| d.text())
            .collect::<Vec<_>>()
            .join("");
        itunes_roman.push(txt.split_whitespace().collect::<Vec<_>>().join(" "));
    }

    let mut title: Option<String> = None;
    let mut artist: Option<String> = None;
    for m in doc.descendants().filter(|n| n.tag_name().name() == "meta") {
        match local_attr(m, "key") {
            Some("musicName") => title = local_attr(m, "value").map(str::trim).filter(|s| !s.is_empty()).map(str::to_string),
            Some("artists") => artist = local_attr(m, "value").map(str::trim).filter(|s| !s.is_empty()).map(str::to_string),
            _ => {}
        }
    }

    let mut lines: Vec<LyricLine> = Vec::new();
    let mut main_idx = 0usize;

    let mut main_paragraphs: Vec<Node<'_, '_>> = Vec::new();
    for p in doc.descendants().filter(|n| n.has_tag_name("p")) {
        main_paragraphs.push(p);
    }

    // Only explicit `type="person"` agents are lead vocalists (duet partners).
    // `type="group"` is choir and `type="other"` is ad-lib/spoken interjections.
    let person_agents: Vec<String> = doc
        .descendants()
        .filter(|n| n.has_tag_name("agent") && local_attr(*n, "type") == Some("person"))
        .filter_map(|n| local_attr(n, "id").map(str::to_string))
        .collect();
    let mut ordered_persons: Vec<String> = Vec::new();
    for a in &person_agents {
        if !ordered_persons.iter().any(|x| x == a) {
            ordered_persons.push(a.clone());
        }
    }
    let has_duet = ordered_persons.len() >= 2;
    let person_set: std::collections::HashSet<&str> = ordered_persons.iter().map(String::as_str).collect();

    for p in main_paragraphs {
        let mut start = attr_time(p, "begin").unwrap_or(0);
        let end_attr = attr_time(p, "end").or_else(|| attr_time(p, "dur").map(|d| start.saturating_add(d)));
        let mut words = parse_word_spans(p, start, end_attr.unwrap_or(start + 2000));
        if let Some(first) = words.first() {
            if attr_time(p, "begin").is_none() {
                start = first.start_ms;
            }
        }

        // Duets via ttm:agent (local attribute name "agent").
        let agent = local_attr(p, "agent");
        let is_group_agent = agent
            .and_then(|a| agent_types.get(a))
            .map(|t| t == "group")
            .unwrap_or(false);
        let is_duet_val = if !has_duet || is_group_agent {
            None
        } else {
            Some(agent.map(|a| a != ordered_persons[0] && person_set.contains(a)).unwrap_or(false))
        };

        // Extract translations / roman / background vocals from direct children.
        let mut translation: Option<String> = None;
        let mut romanization: Option<String> = None;
        let mut bg_lines: Vec<LyricLine> = Vec::new();
        for child in p.children().filter(|c| c.is_element()) {
            match role_of(child) {
                Some("x-translation") => {
                    let t = plain_subline_text(child);
                    if !t.is_empty() {
                        translation = Some(t);
                    }
                }
                Some("x-roman") => {
                    let r = plain_subline_text(child);
                    if !r.is_empty() {
                        romanization = Some(r);
                    }
                }
                Some("x-bg") => {
                    let (bs, be) = node_time_range(child, start);
                    let mut bg_words = parse_word_spans(child, bs, be);
                    if bg_words.is_empty() {
                        let bt = visible_text_excluding_roles(child).trim().to_string();
                        if bt.is_empty() {
                            continue;
                        }
                        bg_words.push(LyricWord { start_ms: bs, end_ms: be, text: bt });
                    }
                    let bg_text: String = bg_words.iter().map(|w| w.text.as_str()).collect::<String>().trim().to_string();
                    let bg_start = bg_words.iter().map(|w| w.start_ms).min().unwrap_or(bs);
                    let bg_end = bg_words.iter().map(|w| w.end_ms).max().unwrap_or(be).max(bg_start + 50);
                    let mut bg_trans = None;
                    let mut bg_roman = None;
                    for sub in child.children().filter(|c| c.is_element()) {
                        match role_of(sub) {
                            Some("x-translation") => {
                                let t = plain_subline_text(sub);
                                if !t.is_empty() { bg_trans = Some(t); }
                            }
                            Some("x-roman") => {
                                let r = plain_subline_text(sub);
                                if !r.is_empty() { bg_roman = Some(r); }
                            }
                            _ => {}
                        }
                    }
                    bg_lines.push(LyricLine {
                        time_ms: bg_start,
                        end_ms: Some(bg_end),
                        text: bg_text,
                        translation: bg_trans,
                        words: bg_words,
                        romanization: bg_roman,
                        is_bg: Some(true),
                        is_duet: is_duet_val,
                    });
                }
                _ => {}
            }
        }

        // Main line text: prefer joined word texts; fallback to visible text.
        let text = if words.is_empty() {
            visible_text_excluding_roles(p).trim().to_string()
        } else {
            words.iter().map(|w| w.text.as_str()).collect::<String>().trim().to_string()
        };
        if text.is_empty() || is_credit_line(&text) {
            continue;
        }

        if translation.is_none() && main_idx < itunes_trans.len() {
            let t = itunes_trans[main_idx].trim();
            if !t.is_empty() {
                translation = Some(t.to_string());
            }
        }
        if romanization.is_none() && main_idx < itunes_roman.len() {
            let r = itunes_roman[main_idx].trim();
            if !r.is_empty() {
                romanization = Some(r.to_string());
            }
        }
        main_idx += 1;

        let computed_end = words.iter().map(|w| w.end_ms).max().unwrap_or(start + 500).max(start + 50);
        let line_end = end_attr.unwrap_or(computed_end).max(start + 50);
        for w in &mut words {
            if w.end_ms < w.start_ms {
                w.end_ms = w.start_ms;
            }
        }

        lines.push(LyricLine {
            time_ms: start,
            end_ms: Some(line_end),
            text,
            translation,
            words,
            romanization,
            is_bg: Some(false),
            is_duet: is_duet_val,
        });
        // Attach background lines right after their parent main line.
        lines.extend(bg_lines);
    }

    // Compute line end boundaries from next non-BG main line start when missing.
    let starts: Vec<i64> = lines.iter().filter(|l| l.is_bg != Some(true)).map(|l| l.time_ms).collect();
    let mut main_i = 0usize;
    for i in 0..lines.len() {
        if lines[i].is_bg == Some(true) {
            continue;
        }
        let next_start = starts.get(main_i + 1).copied();
        main_i += 1;
        let cur_end = lines[i].end_ms.unwrap_or(lines[i].time_ms + 500);
        if let Some(ns) = next_start {
            if ns > lines[i].time_ms && cur_end > ns {
                lines[i].end_ms = Some(ns);
                for w in &mut lines[i].words {
                    if w.end_ms > ns {
                        w.end_ms = ns.max(w.start_ms);
                    }
                }
            }
        }
    }

    if duration_ms <= 0 {
        duration_ms = lines.iter().filter_map(|l| l.end_ms).max().unwrap_or(0);
    }
    if lines.is_empty() {
        return Err("TTML 中没有可用歌词行".into());
    }

    Ok(TtmlParsed { lines, duration_ms, title, artist })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_times_including_mm_ss_format() {
        assert_eq!(parse_time_ms("04:25.541"), Some(265_541));
        assert_eq!(parse_time_ms("00:29.231"), Some(29_231));
        assert_eq!(parse_time_ms("01:02:03.500"), Some(3_723_500));
        assert_eq!(parse_time_ms("1.5s"), Some(1_500));
        assert_eq!(parse_time_ms("250ms"), Some(250));
        assert_eq!(parse_time_ms("02:03"), Some(123_000));
    }

    #[test]
    fn parses_words_bg_translation_roman_and_duets() {
        let xml = r##"<?xml version="1.0"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
<head><metadata xmlns=""><ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/><ttm:agent type="group" xml:id="g1"/></metadata></head>
<body dur="20s"><div>
<p begin="00:01.000" end="00:03.000" ttm:agent="v1">
  <span begin="00:01.000" end="00:01.500">Hello </span><span begin="00:01.500" end="00:02.000">world</span>
  <span ttm:role="x-bg" begin="00:01.600" end="00:02.800"><span begin="00:01.600" end="00:02.100">oh </span><span begin="00:02.100" end="00:02.800">yeah</span></span>
  <span ttm:role="x-translation" xml:lang="zh-CN">你好世界</span>
  <span ttm:role="x-roman">kon'ya</span>
</p>
<p begin="00:03.500" end="00:05.000" ttm:agent="v2">
  <span begin="00:03.500" end="00:04.000">第二 </span><span begin="00:04.000" end="00:05.000">句</span>
</p>
<p begin="00:06.000" end="00:08.000" ttm:agent="g1">
  <span begin="00:06.000" end="00:07.000">合唱</span>
</p>
</div></body></tt>"##;
        let parsed = parse_ttml(xml).unwrap();
        assert_eq!(parsed.duration_ms, 20_000);
        assert_eq!(parsed.lines.len(), 4);
        let main0 = &parsed.lines[0];
        assert_eq!(main0.text, "Hello world");
        assert_eq!(main0.time_ms, 1_000);
        assert_eq!(main0.words.len(), 2);
        assert_eq!(main0.words[0].text, "Hello ");
        assert_eq!(main0.translation.as_deref(), Some("你好世界"));
        assert_eq!(main0.romanization.as_deref(), Some("kon'ya"));
        assert_eq!(main0.is_duet, Some(false));

        let bg = &parsed.lines[1];
        assert_eq!(bg.is_bg, Some(true));
        assert_eq!(bg.text, "oh yeah");
        assert_eq!(bg.words[0].start_ms, 1_600);
        assert_eq!(bg.end_ms, Some(2_800));

        let main1 = &parsed.lines[2];
        assert_eq!(main1.is_bg, Some(false));
        assert_eq!(main1.is_duet, Some(true)); // v2 is second vocalist -> right aligned
        assert_eq!(main1.text, "第二 句");

        let main2 = &parsed.lines[3];
        assert_eq!(main2.is_duet, None); // group agent is never marked duet-right

        // Non-alternating sequence v1, v2, v2 keeps v2 on the right consistently.
        let xml2 = r##"<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
<head><metadata><ttm:agent type="person" xml:id="v1"/><ttm:agent type="person" xml:id="v2"/><ttm:agent type="other" xml:id="v3"/></metadata></head>
<body><div>
<p begin="00:01.00" end="00:02.00" ttm:agent="v1">A1</p>
<p begin="00:02.00" end="00:03.00" ttm:agent="v2">B1</p>
<p begin="00:03.00" end="00:04.00" ttm:agent="v2">B2</p>
<p begin="00:04.00" end="00:05.00" ttm:agent="v3">Adlib</p>
</div></body></tt>"##;
        let p2 = parse_ttml(xml2).unwrap();
        assert_eq!(p2.lines.iter().map(|l| l.is_duet).collect::<Vec<_>>(), vec![Some(false), Some(true), Some(true), Some(false)]);

        // Single vocalist never triggers duet layout.
        let xml3 = r##"<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
<head><metadata><ttm:agent type="person" xml:id="v1"/><ttm:agent type="other" xml:id="v3"/></metadata></head>
<body><div><p begin="00:01.00" end="00:02.00" ttm:agent="v1">Solo</p><p begin="00:02.00" end="00:03.00" ttm:agent="v3">Oh yeah</p></div></body></tt>"##;
        let p3 = parse_ttml(xml3).unwrap();
        assert_eq!(p3.lines[0].is_duet, None);
    }
}
