import { LyricPlayer, LayoutAlignAnchor, LayoutReason } from "@applemusic-like-lyrics/core";

// Bridge between native Swift/AVPlayer and AMLL DomLyricPlayer inside WKWebView.
// - Swift sends sparse clock anchors; between anchors JS advances media time
//   locally in its requestAnimationFrame loop (no per-frame IPC).
// - `renderFrame` runs the exact same `stepAt` for deterministic testing.
// - User line clicks post { type: "seek", timeMs } to window.webkit.messageHandlers.amllBridge.

function postToSwift(payload) {
  try {
    const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.amllBridge;
    if (handler) handler.postMessage(payload);
  } catch (_) {}
}

let lastError = "";
let roLoopNotices = 0;;

function reportCaught(where, e) {
  const msg = e && e.message ? String(e.message) : String(e);
  const stack = e && e.stack ? String(e.stack).slice(0, 1200) : "";
  lastError = `${where}: ${msg} | ${stack}`;
  postToSwift({ type: "jsError", message: `[${where}] ${msg}`, stack });
}

function isBenignROLoop(msg) {
  const s = String(msg || "");
  return s.indexOf("ResizeObserver loop") !== -1;
}

window.onerror = function (message, source, lineno, colno, error) {
  if (isBenignROLoop(message)) {
    roLoopNotices += 1;
    return true;
  }
  const stack = error && error.stack ? String(error.stack) : "";
  lastError = `${message} | ${stack}`.slice(0, 1200);
  postToSwift({ type: "jsError", message: String(message), line: lineno || 0, col: colno || 0, stack: lastError });
  return false;
};
window.addEventListener("unhandledrejection", function (ev) {
  reportCaught("unhandledrejection", ev.reason);
});

const rootEl = document.getElementById("amll-root");
const player = new LyricPlayer();
const playerEl = player.getElement();
rootEl.appendChild(playerEl);

playerEl.style.position = "absolute";
playerEl.style.inset = "0";
playerEl.style.width = "100%";
playerEl.style.height = "100%";

player.setAlignAnchor(LayoutAlignAnchor.Center);
player.setAlignPosition(0.5);
player.setWordFadeWidth(0.5);
player.setEnableScale(true);
player.setEnableSpring(true);
player.setEnableBlur(true);
player.setEnableAutoSeekDetection(true);
player.setOptimizeOptions({
  normalizeSpaces: true,
  resetLineTimestamps: true,
  cleanUnintentionalOverlaps: true,
  tryAdvanceStartTime: true,
});

let rawLineStarts = [];
let fontSizePx = 30;
let loadCount = 0;

let anchorMs = 0;
let anchorPerfNow = performance.now();
let isPlaying = false;
let rate = 1;
let motionEnabled = true;
let translationEnabled = true;
let isDarkMode = true;

function applyAppearance() {
  rootEl.classList.toggle("amll-light", !isDarkMode);
  playerEl.style.setProperty("--amll-lp-color", isDarkMode ? "#FFFFFF" : "rgba(24,21,32,0.90)");
  playerEl.style.setProperty("--amll-lp-hover-bg-color", isDarkMode ? "#fff1" : "rgba(0,0,0,0.05)");
}
applyAppearance();
let previewLoopMs = 0;
let previewStartPerf = performance.now();
let previewLastLoop = 0;
let needSeekFlag = true;

const MAX_STAT_SAMPLES = 600;
const STATIC_STEP_INTERVAL_MS = 200;

let rafId = 0;
let lastFrameNow = performance.now();
let lastStaticStepNow = 0;
let idleFramesLeft = 0;
let destroyed = false;
let active = true;
let manualMode = false;

let stats = null;
function resetStats() {
  stats = {
    startedAt: performance.now(),
    lastSampleFrameNow: 0,
    skipFrames: 2,
    maxDelta: 0,
    deltas: [],
    deltaCursor: 0,
  };
}
resetStats();

function computeMediaMs(now) {
  if (previewLoopMs > 0) {
    return (now - previewStartPerf) % previewLoopMs;
  }
  return isPlaying ? anchorMs + Math.max(0, now - anchorPerfNow) * rate : anchorMs;
}

function ensureLoop(keepAliveMs = 0) {
  if (destroyed || !active || manualMode) return;
  if (previewLoopMs > 0) keepAliveMs = Math.max(keepAliveMs, 1_000_000_000);
  if (keepAliveMs > 0) {
    idleFramesLeft = Math.max(idleFramesLeft, Math.ceil(keepAliveMs / 16.7));
  }
  if (!rafId) {
    lastFrameNow = performance.now();
    rafId = requestAnimationFrame(tick);
  }
}

let lastAnimPlaying = null;

function syncPlayState(force = false) {
  const animPlaying = previewLoopMs > 0 ? true : (isPlaying && motionEnabled);
  if (force || lastAnimPlaying !== animPlaying) {
    lastAnimPlaying = animPlaying;
    if (animPlaying) player.resume();
    else player.pause();
  }
}

function stepAt(mediaMs, dtMs, doSeek) {
  try {
    if (!player.isPageVisible && active && manualMode) player.isPageVisible = true;
    syncPlayState(false);
    player.setCurrentTime(mediaMs, doSeek);
    player.update(dtMs);
  } catch (e) {
    reportCaught("stepAt", e);
  }
}

function tick(now) {
  rafId = 0;
  try {
    tickInner(now);
  } catch (e) {
    reportCaught("tick", e);
    ensureLoop(500);
  }
}

function tickInner(now) {
  if (destroyed || !active) return;

  const dt = Math.max(0, now - lastFrameNow);
  lastFrameNow = now;
  const mediaMs = computeMediaMs(now);
  let doSeek = needSeekFlag;
  needSeekFlag = false;

  if (previewLoopMs > 0) {
    const loopIdx = Math.floor((now - previewStartPerf) / previewLoopMs);
    if (loopIdx !== previewLastLoop) {
      previewLastLoop = loopIdx;
      doSeek = true;
    }
  }

  const isStaticPlayback = !motionEnabled && previewLoopMs <= 0;
  if (!isStaticPlayback || doSeek || idleFramesLeft > 0 || now - lastStaticStepNow >= STATIC_STEP_INTERVAL_MS) {
    lastStaticStepNow = now;
    stepAt(mediaMs, dt, doSeek);
  }

  if (stats && isPlaying && !doSeek) {
    if (stats.skipFrames > 0) {
      stats.skipFrames -= 1;
      stats.lastSampleFrameNow = now;
    } else if (stats.lastSampleFrameNow > 0 && now > stats.lastSampleFrameNow) {
      const sampleDt = now - stats.lastSampleFrameNow;
      if (stats.deltas.length < MAX_STAT_SAMPLES) {
        stats.deltas.push(sampleDt);
      } else {
        stats.deltas[stats.deltaCursor] = sampleDt;
        stats.deltaCursor = (stats.deltaCursor + 1) % MAX_STAT_SAMPLES;
      }
      if (sampleDt > stats.maxDelta) stats.maxDelta = sampleDt;
      stats.lastSampleFrameNow = now;
    }
  } else if (stats) {
    stats.lastSampleFrameNow = now;
    if (doSeek) stats.skipFrames = 1;
  }

  if (previewLoopMs > 0 || isPlaying || idleFramesLeft > 0) {
    if (!isPlaying && previewLoopMs <= 0) idleFramesLeft -= 1;
    rafId = requestAnimationFrame(tick);
  }
}

player.addEventListener("line-click", (evt) => {
  try {
    let lineStart = null;
    if (evt.line && typeof evt.line.getLine === "function") {
      const lineObj = evt.line.getLine();
      if (lineObj && typeof lineObj.startTime === "number") lineStart = lineObj.startTime;
    }

    let targetMs = null;
    if (typeof lineStart === "number" && rawLineStarts.length > 0) {
      let lo = 0;
      let hi = rawLineStarts.length - 1;
      let bestIdx = 0;
      let bestDiff = Infinity;
      while (lo <= hi) {
        const mid = (lo + hi) >> 1;
        const v = rawLineStarts[mid];
        const diff = Math.abs(v - lineStart);
        if (diff < bestDiff) {
          bestDiff = diff;
          bestIdx = mid;
        }
        if (v < lineStart) lo = mid + 1;
        else hi = mid - 1;
      }
      if (bestDiff <= 5000) targetMs = rawLineStarts[bestIdx];
    }
    if (targetMs === null) {
      const idx = evt.lineIndex;
      if (idx >= 0 && idx < rawLineStarts.length) targetMs = rawLineStarts[idx];
    }

    if (targetMs !== null) {
      if (previewLoopMs > 0) {
        previewStartPerf = performance.now() - (targetMs % previewLoopMs) - 10;
        previewLastLoop = 0;
        needSeekFlag = true;
        ensureLoop(1000);
      } else {
        postToSwift({ type: "seek", timeMs: targetMs });
        applyClock({ ms: targetMs + 10, isPlaying, rate, isSeek: true });
      }
    }
  } catch (e) {
    reportCaught("line-click", e);
  }
});

function toAmllWord(w) {
  const s = typeof w.startMs === "number" ? w.startMs : 0;
  const e = typeof w.endMs === "number" ? w.endMs : s;
  return {
    startTime: s,
    endTime: Math.max(s + 30, e),
    word: typeof w.text === "string" ? w.text : "",
  };
}

function convertLines(lines) {
  const out = [];
  for (const line of lines || []) {
    const start = typeof line.timeMs === "number" ? line.timeMs : 0;
    const rawEnd = typeof line.endMs === "number" && line.endMs > start ? line.endMs : start + 2500;
    const rawWords = Array.isArray(line.words) ? line.words.filter((w) => w && typeof w.text === "string") : [];

    let words;
    if (rawWords.length > 0) {
      words = rawWords.map(toAmllWord);
    } else {
      words = [{ startTime: start, endTime: rawEnd, word: line.text || "" }];
    }

    let end = rawEnd;
    if (words.length > 0) {
      const lastWordEnd = words[words.length - 1].endTime;
      if (end <= start || lastWordEnd < end) end = Math.max(lastWordEnd, start + 100);
    }
    if (end <= start) end = start + 500;

    let isBG = line.isBg === true;
    if (!isBG && (line.isBg === null || line.isBg === undefined)) {
      const rawText = (line.text || "").trim();
      if ((rawText.startsWith("（") && rawText.endsWith("）")) || (rawText.startsWith("(") && rawText.endsWith(")"))) {
        isBG = true;
      }
    }

    out.push({
      words,
      translatedLyric: typeof line.translation === "string" ? line.translation : "",
      romanLyric: typeof line.romanization === "string" ? line.romanization : "",
      startTime: start,
      endTime: end,
      isBG,
      isDuet: line.isDuet === true,
    });
  }
  out.sort((a, b) => a.startTime - b.startTime);
  return out;
}

function applyClock(msg) {
  try {
    if (destroyed || previewLoopMs > 0) return;
    anchorMs = typeof msg.ms === "number" && Number.isFinite(msg.ms) ? msg.ms : 0;
    anchorPerfNow = performance.now();
    isPlaying = !!msg.isPlaying;
    rate = typeof msg.rate === "number" && msg.rate > 0 ? msg.rate : 1;
    if (msg.isSeek) needSeekFlag = true;

    syncPlayState(false);

    if (isPlaying) ensureLoop(0);
    else ensureLoop(1200);
  } catch (e) {
    reportCaught("applyClock", e);
  }
}

function applyOptions(opts) {
  try {
    if (!opts || destroyed) return;
    if (typeof opts.fontSize === "number" && opts.fontSize >= 12) {
      fontSizePx = opts.fontSize;
      playerEl.style.setProperty("--amll-lp-font-size", `${fontSizePx}px`);
      playerEl.style.fontSize = `${fontSizePx}px`;
      player.onResize();
    }
    if (typeof opts.motionEnabled === "boolean") {
      motionEnabled = opts.motionEnabled;
      player.setEnableSpring(motionEnabled);
      player.setEnableScale(motionEnabled);
      player.setEnableBlur(motionEnabled);
      syncPlayState(false);
    }
    if (typeof opts.translationEnabled === "boolean") {
      translationEnabled = opts.translationEnabled;
      rootEl.classList.toggle("amll-hide-trans", !translationEnabled);
    }
    if (typeof opts.enableBlur === "boolean") player.setEnableBlur(opts.enableBlur);
    if (typeof opts.enableScale === "boolean") player.setEnableScale(opts.enableScale);
    if (typeof opts.enableSpring === "boolean") player.setEnableSpring(opts.enableSpring);
    if (typeof opts.alignPosition === "number") {
      player.setAlignPosition(opts.alignPosition);
      if (player.calcLayout) player.calcLayout(LayoutReason.Resize);
      else player.onResize();
    }
    if (typeof opts.hidePassedLines === "boolean") player.setHidePassedLines(opts.hidePassedLines);
    if (typeof opts.isDark === "boolean") {
      isDarkMode = opts.isDark;
      applyAppearance();
    }
    ensureLoop(800);
  } catch (e) {
    reportCaught("setOptions", e);
  }
}

window.AuraAMLL = {
  ready: true,

  loadLyrics(payload) {
    try {
      if (destroyed) return;
      loadCount += 1;
      const lines = convertLines(payload.lines || []);
      rawLineStarts = (payload.lines || [])
        .map((l) => l.timeMs || 0)
        .sort((a, b) => a - b);

      playerEl.style.setProperty("--amll-lp-font-size", `${fontSizePx}px`);
      playerEl.style.fontSize = `${fontSizePx}px`;
      applyAppearance();

      const initMs = typeof payload.initialTimeMs === "number" ? payload.initialTimeMs : 0;
      player.setLyricLines(lines, initMs);
      lastAnimPlaying = null;
      syncPlayState(true);
      anchorMs = initMs;
      anchorPerfNow = performance.now();
      needSeekFlag = true;
      player.setCurrentTime(initMs, true);
      player.update(16);
      ensureLoop(1500);
      postToSwift({ type: "lyricsLoaded", count: lines.length });
    } catch (e) {
      reportCaught("loadLyrics", e);
    }
  },

  setClock(msg) {
    applyClock(msg || {});
  },

  setOptions(opts) {
    applyOptions(opts || {});
  },

  freezeFrame(timeMs) {
    try {
      if (!active) active = true;
      manualMode = true;
      if (rafId) {
        cancelAnimationFrame(rafId);
        rafId = 0;
      }
      previewLoopMs = 0;
      isPlaying = true;
      anchorMs = typeof timeMs === "number" ? timeMs : 0;
      anchorPerfNow = performance.now();
      needSeekFlag = false;
      syncPlayState(true);

      player.setCurrentTime(anchorMs, true);
      player.update(16);

      // ResizeObserver notifications are suspended while page rendering is paused
      // (locked screen); feed measured group and bgWrapper sizes directly.
      const groups = player.currentLyricGroups || [];
      for (const group of groups) {
        const el = group.getElement ? group.getElement() : group.element;
        if (el && el.isConnected) {
          const w = el.offsetWidth || 0;
          const h = el.offsetHeight || 0;
          if (h > 0) {
            if (player.lyricGroupSize) player.lyricGroupSize.set(group, [w, h]);
            if (group.onLineSizeChange) group.onLineSizeChange([w, h]);
            if (player.lyricGroupIndexMap && player.layoutCalculator) {
              const idx = player.lyricGroupIndexMap.get(group) ?? -1;
              if (idx !== -1) player.layoutCalculator.setLineHeight(idx, h);
            }
          }
        }
        const bg = group.bgWrapper;
        if (bg && bg.isConnected && group.onBgSizeChange) {
          group.onBgSizeChange([bg.offsetWidth || 0, bg.offsetHeight || 0]);
        }
      }
      if (player.calcLayout) player.calcLayout(LayoutReason.Resize);

      // Converge JS springs (posY, bgSlideY, scale, blur) at fixed media time.
      // player.update(dt) advances springs without advancing media clock.
      for (let i = 0; i < 48; i++) {
        player.update(16);
      }

      // Pin WAAPI word & mask animations to exact relative media time and pause
      // them in place (without touching layout classes or spring positions).
      for (const group of groups) {
        for (const lineEl of [group.mainLine, group.bgLine]) {
          if (!lineEl || !lineEl.isEnabled) continue;
          try {
            const lineObj = lineEl.getLine();
            const rel = Math.max(0, anchorMs - (lineObj ? lineObj.startTime : 0));
            for (const word of lineEl.splittedWords || []) {
              for (const a of word.elementAnimations || []) {
                try { a.currentTime = rel; a.pause(); } catch (_) {}
              }
            }
            if (lineEl.maskAnimator) lineEl.maskAnimator.setCurrentTime(rel, false);
          } catch (_) {}
        }
      }
      const all = document.getAnimations();
      for (const a of all) {
        try {
          if (a instanceof CSSTransition || (typeof CSSAnimation !== "undefined" && a instanceof CSSAnimation) || a.id === "") {
            a.finish();
          }
        } catch (_) {}
      }
    } catch (e) {
      reportCaught("freezeFrame", e);
    }
  },

  setManualMode(flag) {
    manualMode = !!flag;
    if (manualMode && rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
  },

  renderFrame(timeMs, dtMs, isSeek, playing) {
    if (destroyed) return;
    if (!active) active = true;
    needSeekFlag = false;
    const ms = typeof timeMs === "number" ? timeMs : 0;
    if (typeof playing === "boolean") isPlaying = playing;
    anchorMs = ms;
    anchorPerfNow = performance.now();
    stepAt(ms, typeof dtMs === "number" ? dtMs : 16.67, !!isSeek);
  },

  stepBatch(fromMs, count, stepMs, playing, isSeekFirst, flushLayout) {
    if (destroyed) return { totalMs: 0, perFrameMs: 0, maxFrameMs: 0 };
    manualMode = true;
    if (rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
    if (typeof playing === "boolean") isPlaying = playing;
    const n = Math.max(1, Math.floor(count));
    const dt = typeof stepMs === "number" ? stepMs : 16.6667;
    let t = typeof fromMs === "number" ? fromMs : 0;
    let maxFrameMs = 0;
    const t0 = performance.now();
    for (let i = 0; i < n; i++) {
      const f0 = performance.now();
      needSeekFlag = false;
      stepAt(t, dt, isSeekFirst === true && i === 0);
      if (flushLayout) {
        void playerEl.offsetHeight;
      }
      const f1 = performance.now();
      const d = f1 - f0;
      if (d > maxFrameMs) maxFrameMs = d;
      t += dt;
    }
    const t1 = performance.now();
    anchorMs = t - dt;
    anchorPerfNow = performance.now();
    return { totalMs: t1 - t0, perFrameMs: (t1 - t0) / n, maxFrameMs };
  },

  settleCssTransitions() {
    try {
      const all = document.getAnimations();
      for (const a of all) {
        // Named animations (fade-word-*, float-word, emphasize-*) are driven by AMLL
        // timestamps; finishing them would destroy the karaoke sweep position.
        // Only settle CSS transitions/animations and unnamed activation crossfades.
        if (a instanceof CSSTransition || (typeof CSSAnimation !== "undefined" && a instanceof CSSAnimation) || a.id === "") {
          try { a.finish(); } catch (_) {}
        }
      }
    } catch (e) {
      reportCaught("settleCss", e);
    }
  },

  setStaticTime(ms) {
    try {
      previewLoopMs = 0;
      anchorMs = typeof ms === "number" ? ms : 0;
      anchorPerfNow = performance.now();
      isPlaying = false;
      lastAnimPlaying = null;
      syncPlayState(true);
      needSeekFlag = false;
      player.setCurrentTime(anchorMs, true);
      player.update(16);
      ensureLoop(1500);
    } catch (e) {
      reportCaught("setStaticTime", e);
    }
  },

  setPreview(loopMs) {
    previewLoopMs = typeof loopMs === "number" && loopMs > 0 ? loopMs : 0;
    previewStartPerf = performance.now();
    previewLastLoop = 0;
    needSeekFlag = true;
    lastAnimPlaying = null;
    syncPlayState(true);
    ensureLoop(previewLoopMs > 0 ? 1_000_000_000 : 1000);
  },

  setActive(flag) {
    active = !!flag;
    try { player.isPageVisible = active; } catch (_) {}
    if (active) {
      ensureLoop(600);
    } else if (rafId) {
      cancelAnimationFrame(rafId);
      rafId = 0;
    }
  },

  resetStats() {
    resetStats();
  },

  getStats() {
    const now = performance.now();
    const elapsedMs = Math.max(1, now - (stats ? stats.startedAt : now));
    const raw = stats ? stats.deltas.slice() : [];
    const ds = raw.slice().sort((a, b) => a - b);
    const p50 = ds.length > 0 ? ds[Math.floor(ds.length * 0.5)] : 0;
    const p95 = ds.length > 0 ? ds[Math.min(ds.length - 1, Math.floor(ds.length * 0.95))] : 0;
    const avgDelta = raw.length > 0 ? raw.reduce((a, b) => a + b, 0) / raw.length : 0;
    return {
      elapsedMs,
      frames: raw.length,
      medianDeltaMs: p50,
      medianFps: p50 > 0 ? 1000 / p50 : 0,
      avgDeltaMs: avgDelta,
      p95DeltaMs: p95,
      maxDeltaMs: stats ? stats.maxDelta : 0,
      framesOver20ms: raw.filter((d) => d > 20).length,
      framesOver34ms: raw.filter((d) => d > 34).length,
      currentMediaMs: player.getCurrentTime(),
      computedMediaMsNow: computeMediaMs(performance.now()),
      roLoopNotices,
      isPlaying: player.getIsPlaying(),
      domCount: document.getElementsByTagName("*").length,
      lineWrapperCount: playerEl.querySelectorAll("*").length,
      groupsCount: player.currentLyricGroups ? player.currentLyricGroups.length : -1,
      rawLinesCount: player.getLyricLines ? player.getLyricLines().length : -1,
      loadCount,
      playerW: player.size ? player.size[0] : -1,
      playerH: player.size ? player.size[1] : -1,
      visibilityState: document.visibilityState || "",
      hasHiddenProp: document.hidden ? 1 : 0,
      lastError,
    };
  },

  destroy() {
    destroyed = true;
    if (rafId) cancelAnimationFrame(rafId);
    rafId = 0;
    try { player.dispose(); } catch (_) {}
  },
};

rootEl.addEventListener("wheel", () => ensureLoop(1500), { passive: true });
rootEl.addEventListener("pointerdown", () => ensureLoop(1500), { passive: true });
window.addEventListener("resize", () => ensureLoop(600));
document.addEventListener("visibilitychange", () => {
  if (document.hidden) {
    if (rafId) cancelAnimationFrame(rafId);
    rafId = 0;
  } else {
    anchorPerfNow = performance.now();
    ensureLoop(800);
  }
});

postToSwift({ type: "bridgeReady" });
