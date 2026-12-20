pub mod bilibili;
pub mod lx;
pub mod music_playlists;

pub const SOURCE_BILIBILI: &str = "bilibili";
pub const SOURCE_LOCAL: &str = "local";
pub const SOURCE_NETEASE: &str = "netease";
pub const SOURCE_QQ: &str = "qq";
pub const SOURCE_KUGOU: &str = "kugou";
pub const SOURCE_KUWO: &str = "kuwo";
pub const SOURCE_MIGU: &str = "migu";

pub fn source_label(source: &str) -> &'static str {
    match source {
        SOURCE_BILIBILI => "Bilibili",
        SOURCE_LOCAL => "本地",
        SOURCE_NETEASE => "网易云音乐",
        SOURCE_QQ => "QQ音乐",
        SOURCE_KUGOU => "酷狗音乐",
        SOURCE_KUWO => "酷我音乐",
        SOURCE_MIGU => "咪咕音乐",
        _ => "未知来源",
    }
}

/// Referer needed to fetch cover art / media from a platform CDN.
pub fn referer_for_url(url: &str) -> Option<&'static str> {
    let u = url.to_lowercase();
    if u.contains("hdslb.com") || u.contains("biliimg.com") {
        Some("https://www.bilibili.com/")
    } else if u.contains("126.net") || u.contains("music.163.com") {
        Some("https://music.163.com/")
    } else if u.contains("gtimg.cn") || u.contains("qqmusic.qq.com") || u.contains("y.qq.com") {
        Some("https://y.qq.com/")
    } else if u.contains("kugou.com") || u.contains("kgimg.com") || u.contains("kugou.net") {
        Some("https://www.kugou.com/")
    } else if u.contains("kuwo.cn") || u.contains("kwcdn.com") {
        Some("https://www.kuwo.cn/")
    } else if u.contains("migu.cn") || u.contains("musicapp.com") {
        Some("https://music.migu.cn/")
    } else {
        None
    }
}
