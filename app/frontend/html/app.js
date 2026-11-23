// Relative URLs so the page works at / locally, on a NodePort, and behind Traefik.
const REFRESH_MS = 5000;
const MAX_EVENTS = 8;
const SPARK_POINTS = 30;
const REDUCED_MOTION = window.matchMedia("(prefers-reduced-motion: reduce)").matches;

const ACCENT = {
  frontend: "var(--c-frontend)",
  api: "var(--c-api)",
  stats: "var(--c-stats)",
  database: "var(--c-db)",
};

const $ = (id) => document.getElementById(id);
const latencies = [];
const prev = {}; // last seen values, for change detection

// ---------- small helpers ----------

function flash(el) {
  el.classList.remove("flash");
  void el.offsetWidth; // restart the CSS animation
  el.classList.add("flash");
}

function restartProgress() {
  const bar = $("progress-bar");
  bar.classList.remove("run");
  void bar.offsetWidth;
  bar.classList.add("run");
}

function countUp(el, to) {
  const from = Number(el.dataset.value ?? 0);
  el.dataset.value = to;
  if (REDUCED_MOTION || from === to) { el.textContent = to.toLocaleString(); return; }
  const start = performance.now();
  const duration = 900;
  const step = (now) => {
    const t = Math.min(1, (now - start) / duration);
    const eased = 1 - Math.pow(1 - t, 3);
    el.textContent = Math.round(from + (to - from) * eased).toLocaleString();
    if (t < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
}

function logEvent(text, kind = "", accent = "") {
  const li = document.createElement("li");
  if (kind) li.className = kind;
  if (accent) li.style.setProperty("--accent", accent);
  const time = document.createElement("time");
  time.textContent = new Date().toLocaleTimeString();
  const dot = document.createElement("i");
  const span = document.createElement("span");
  span.textContent = text;
  li.append(time, dot, span);
  const list = $("events");
  list.prepend(li);
  while (list.children.length > MAX_EVENTS) list.lastElementChild.remove();
}

// Log only when a value differs from the previous poll (not on the first one).
function changed(key, value) {
  const had = key in prev;
  const old = prev[key];
  prev[key] = value;
  return had && old !== value ? { old } : null;
}

// ---------- rendering ----------

function setCard(id, state, values, stateText) {
  const card = $(id);
  card.classList.toggle("ok", state === true);
  card.classList.toggle("bad", state === false);
  card.querySelector(".state").textContent =
    stateText ?? (state === true ? "Operational" : state === false ? "Unavailable" : "Not applicable");
  for (const [key, value] of Object.entries(values)) {
    const el = card.querySelector(`[data-k="${key}"]`);
    if (!el) continue;
    const text = String(value ?? "–");
    if (el.textContent !== text) {
      const firstFill = el.textContent === "–";
      el.textContent = text;
      if (!firstFill) flash(el); // highlight real changes, not the initial load
    }
  }
}

function setNode(name, state) {
  const node = document.querySelector(`[data-node="${name}"]`);
  node.classList.toggle("ok", state === true);
  node.classList.toggle("bad", state === false);
}

function drawSpark() {
  const w = 120, h = 32, pad = 3;
  if (latencies.length < 2) return;
  const max = Math.max(...latencies) * 1.15;
  const min = Math.min(...latencies) * 0.85;
  const range = Math.max(max - min, 1);
  const pts = latencies.map((v, i) => [
    (i / (latencies.length - 1)) * w,
    h - pad - ((v - min) / range) * (h - pad * 2),
  ]);
  const line = pts.map(([x, y], i) => `${i ? "L" : "M"}${x.toFixed(1)} ${y.toFixed(1)}`).join(" ");
  $("spark-path").setAttribute("d", line);
  $("spark-area").setAttribute("d", `${line} L${pts.at(-1)[0].toFixed(1)} ${h} L0 ${h} Z`);
}

function recordLatency(ms) {
  latencies.push(ms);
  if (latencies.length > SPARK_POINTS) latencies.shift();
  $("latency").textContent = Math.round(ms);
  drawSpark();
}

function renderPods(k8s) {
  const box = $("pods");
  if (!k8s || !k8s.available) return; // keep the "running locally" placeholder

  $("pods-hint").textContent = `Namespace ${k8s.namespace} · grouped by node`;
  const byNode = new Map();
  for (const pod of k8s.pods) {
    const node = pod.node || "unscheduled";
    if (!byNode.has(node)) byNode.set(node, []);
    byNode.get(node).push(pod);
  }

  // Re-render only when the pod set changes, so the pop-in animation means something.
  const signature = JSON.stringify([...byNode].map(([n, ps]) => [n, ps.map((p) => p.name + p.ready)]));
  if (signature === box.dataset.signature) return;
  box.dataset.signature = signature;

  const groups = [...byNode.keys()].sort().map((node) => {
    const pods = byNode.get(node).sort((a, b) => a.name.localeCompare(b.name));
    const group = document.createElement("div");
    group.className = "node-group";
    const header = document.createElement("header");
    const name = document.createElement("b");
    name.textContent = node;
    const count = document.createElement("span");
    count.textContent = `${pods.length} pod${pods.length === 1 ? "" : "s"}`;
    header.append(name, count);

    const chips = document.createElement("div");
    chips.className = "pod-chips";
    pods.forEach((pod, i) => {
      const chip = document.createElement("span");
      chip.className = `pod${pod.ready ? "" : " not-ready"}`;
      chip.style.setProperty("--accent", ACCENT[pod.component] ?? "var(--c-k8s)");
      chip.style.animationDelay = `${i * 50}ms`;
      chip.title = `${pod.component || "pod"} · ${pod.phase}${pod.ready ? " · ready" : " · not ready"}`;
      chip.append(document.createElement("i"), pod.name);
      chips.appendChild(chip);
    });
    group.append(header, chips);
    return group;
  });
  box.replaceChildren(...groups);
}

async function getJSON(url, options) {
  const resp = await fetch(url, { cache: "no-store", ...options });
  if (!resp.ok) throw new Error(`${url}: HTTP ${resp.status}`);
  return resp.json();
}

// ---------- main loop ----------

async function refresh() {
  restartProgress();
  let allOk = true;

  try {
    const fe = await getJSON("version.json");
    setCard("card-frontend", true, fe);
    setNode("frontend", true);
    if (changed("frontend-host", fe.hostname)) logEvent(`Frontend served by ${fe.hostname}`, "", ACCENT.frontend);
  } catch {
    allOk = false;
    setCard("card-frontend", false, {});
    setNode("frontend", false);
  }

  const started = performance.now();
  try {
    const data = await getJSON("api/status");
    recordLatency(performance.now() - started);
    setCard("card-api", true, data.api);
    setNode("api", true);
    if (changed("api-up", true)) logEvent("API is back", "ok");
    if (changed("api-host", data.api.hostname)) logEvent(`API answered from ${data.api.hostname}`, "", ACCENT.api);

    const stats = data.stats;
    if (!stats) {
      allOk = false;
      for (const id of ["card-stats", "card-db", "card-bao", "card-k8s"]) setCard(id, false, {});
      for (const n of ["stats", "db", "bao"]) setNode(n, false);
      if (changed("stats-up", false)) logEvent("Stats service unreachable", "bad");
    } else {
      if (changed("stats-up", true)) logEvent("Stats service is back", "ok");
      setCard("card-stats", true, stats);
      setNode("stats", true);
      if (changed("stats-host", stats.hostname)) logEvent(`Stats answered from ${stats.hostname}`, "", ACCENT.stats);

      const db = stats.database;
      const dbUp = db.status === "up";
      setCard("card-db", dbUp, db);
      setNode("db", dbUp);
      if (!dbUp) allOk = false;
      if (changed("db-up", dbUp)) logEvent(dbUp ? "PostgreSQL is back" : "PostgreSQL is down", dbUp ? "ok" : "bad");
      if (db.visitors != null) {
        countUp($("visitors"), db.visitors);
        const diff = changed("visitors", db.visitors);
        if (diff && db.visitors > diff.old) {
          const n = db.visitors - diff.old;
          logEvent(`${n} new visitor${n === 1 ? "" : "s"} (total ${db.visitors})`, "", ACCENT.database);
        }
      }

      const cfg = stats.config;
      const fromBao = cfg.source.startsWith("openbao");
      setCard("card-bao", fromBao, { source: cfg.source, environment: cfg.data.environment },
        fromBao ? "Secret loaded" : "Using fallback");
      setNode("bao", fromBao);
      $("project-title").textContent = cfg.data.project_title || "Mini Status Hub";
      if (changed("bao-source", cfg.source)) logEvent(`Config source is now ${cfg.source}`, fromBao ? "ok" : "bad");

      const k8s = stats.kubernetes;
      if (k8s.available) {
        setCard("card-k8s", true, { count: k8s.count, namespace: k8s.namespace }, "In cluster");
        setNode("ingress", true);
        countUp($("pod-count"), k8s.count);
        $("pod-sub").textContent = `ready ${k8s.pods.filter((p) => p.ready).length} of ${k8s.count}`;
        const diff = changed("pods", k8s.count);
        if (diff) logEvent(`App pods: ${diff.old} → ${k8s.count}`, "", "var(--c-k8s)");
      } else {
        setCard("card-k8s", null, { count: "n/a", namespace: "local" }, "Local mode");
        setNode("ingress", null);
        $("pod-count").textContent = "local";
        $("pod-sub").textContent = "not running in Kubernetes";
      }
      renderPods(k8s);
    }
  } catch {
    allOk = false;
    setCard("card-api", false, {});
    setNode("api", false);
    if (changed("api-up", false)) logEvent("API unreachable", "bad");
  }

  const overall = $("overall");
  overall.className = `pill ${allOk ? "pill-ok" : "pill-bad"}`;
  overall.querySelector("span").textContent = allOk ? "All systems operational" : "Degraded";
  if (changed("overall", allOk)) logEvent(allOk ? "All systems operational" : "System degraded", allOk ? "ok" : "bad");
  $("updated").textContent = new Date().toLocaleTimeString();
}

// Count this page load once, then poll.
logEvent("Dashboard connected", "ok");
fetch("api/visit", { method: "POST" }).catch(() => {}).finally(() => {
  refresh();
  setInterval(refresh, REFRESH_MS);
});
