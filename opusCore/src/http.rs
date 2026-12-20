use std::time::Duration;

use reqwest::blocking::Client;
use reqwest::header::{HeaderMap, HeaderValue, ACCEPT, ACCEPT_LANGUAGE, ORIGIN, REFERER};

/// A current desktop Chrome UA. Bilibili and the LX platform APIs score the
/// UA, so all API and media requests share one.
pub const UA_WEB: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";

pub fn build_client(timeout_secs: u64, cookie_store: bool) -> Client {
    let mut builder = Client::builder()
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(timeout_secs))
        .user_agent(UA_WEB)
        .redirect(reqwest::redirect::Policy::limited(10));
    if cookie_store {
        builder = builder.cookie_store(true);
    }
    builder.build().expect("failed to build HTTP client")
}

pub fn header_map(pairs: &[(&str, &str)]) -> HeaderMap {
    let mut map = HeaderMap::new();
    for (k, v) in pairs {
        if let (Ok(name), Ok(value)) = (
            reqwest::header::HeaderName::from_bytes(k.as_bytes()),
            HeaderValue::from_str(v),
        ) {
            map.insert(name, value);
        }
    }
    map
}

pub fn browser_json_headers(referer: &str, origin: &str) -> HeaderMap {
    let mut map = header_map(&[
        ("Accept", "application/json, text/plain, */*"),
        ("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8"),
    ]);
    if let Ok(v) = HeaderValue::from_str(referer) {
        map.insert(REFERER, v);
    }
    if let Ok(v) = HeaderValue::from_str(origin) {
        map.insert(ORIGIN, v);
    }
    map.insert(ACCEPT, HeaderValue::from_static("application/json, text/plain, */*"));
    map.insert(ACCEPT_LANGUAGE, HeaderValue::from_static("zh-CN,zh;q=0.9,en;q=0.8"));
    map
}

pub fn strip_html(input: &str) -> String {
    // Bilibili / Kugou search highlights matches with <em class="keyword">…</em>.
    let mut out = String::with_capacity(input.len());
    let mut in_tag = false;
    for ch in input.chars() {
        match ch {
            '<' => in_tag = true,
            '>' => in_tag = false,
            _ if !in_tag => out.push(ch),
            _ => {}
        }
    }
    decode_entities(&out)
}

pub fn decode_entities(input: &str) -> String {
    input
        .replace("&amp;", "&")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&nbsp;", " ")
        .replace("&#x27;", "'")
        .replace("&ldquo;", "“")
        .replace("&rdquo;", "”")
}

/// Parse `"4:30"`, `"1:02:03"` or a numeric string into milliseconds.
pub fn parse_duration_ms(value: &serde_json::Value) -> i64 {
    match value {
        serde_json::Value::Number(n) => {
            let v = n.as_f64().unwrap_or(0.0);
            // Some APIs return seconds, some ms.
            if v > 100_000.0 {
                v as i64
            } else {
                (v * 1000.0) as i64
            }
        }
        serde_json::Value::String(s) => {
            let s = s.trim();
            if s.is_empty() || s == "--" {
                return 0;
            }
            if s.contains(':') {
                // "4:30" → 4m30s, "1:02:03" → 1h2m3s.
                let mut total = 0i64;
                for part in s.split(':') {
                    let p: i64 = part.trim().parse().unwrap_or(0);
                    total = total * 60 + p;
                }
                total * 1000
            } else if let Ok(v) = s.parse::<f64>() {
                (v * 1000.0) as i64
            } else {
                0
            }
        }
        _ => 0,
    }
}

/// Parse a "4:30" style string into milliseconds (for search result fields).
pub fn parse_clock_ms(s: &str) -> i64 {
    parse_duration_ms(&serde_json::Value::String(s.to_string()))
}

pub fn val_str(v: &serde_json::Value) -> String {
    match v {
        serde_json::Value::String(s) => s.clone(),
        serde_json::Value::Number(n) => n.to_string(),
        _ => String::new(),
    }
}

pub fn val_i64(v: &serde_json::Value) -> i64 {
    match v {
        serde_json::Value::Number(n) => n.as_i64().unwrap_or(0),
        serde_json::Value::String(s) => s.trim().parse().unwrap_or(0),
        _ => 0,
    }
}
