(function () {
  var DATA = window.VANTA_DATA || { natives: [] };
  var LIMIT = 300;
  var q = document.getElementById("q");
  var nsSel = document.getElementById("ns");
  var list = document.getElementById("list");
  var hint = document.getElementById("hint");
  var detail = document.getElementById("detail");

  var items = DATA.natives.map(function (n) {
    var parts = n.name.split("::");
    return {
      ns: parts[0], fn: n.name, hash: n.hash, rva: n.rva,
      sig: n.sig || "", sigc: n.sigc || "",
      conf: n.sigconf || "", src: n.sigsrc || "",
      x: n.x || null, ev: n.ev || null
    };
  });
  items.sort(function (a, b) { return a.fn < b.fn ? -1 : a.fn > b.fn ? 1 : 0; });

  var nsCount = {};
  items.forEach(function (it) { nsCount[it.ns] = (nsCount[it.ns] || 0) + 1; });
  Object.keys(nsCount).sort().forEach(function (k) {
    var o = document.createElement("option");
    o.value = k; o.textContent = k + " (" + nsCount[k] + ")";
    nsSel.appendChild(o);
  });

  var withSig = items.filter(function (it) { return it.sig || it.sigc; }).length;
  var withX = items.filter(function (it) { return it.x; }).length;
  document.getElementById("build").textContent = "build " + (DATA.build || "?");
  document.getElementById("counts").textContent =
    items.length.toLocaleString("en-US") + " natives | " +
    Object.keys(nsCount).length + " namespaces | " +
    withSig.toLocaleString("en-US") + " signed | " +
    withX.toLocaleString("en-US") + " cross-checked";

  var current = -1;

  function esc(s) {
    return String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  }

  function cells(sig) {
    if (!sig || sig.indexOf("(") < 0) return null;
    var inside = sig.slice(sig.indexOf("(") + 1, sig.lastIndexOf(")"));
    var args = inside.split(",").filter(function (a) { return a.trim(); });
    var n = 0;
    args.forEach(function (a) {
      var t = a.replace(/\*/g, "").trim().split(/\s+/)[0].toLowerCase();
      n += (t === "vector3" || t === "v3") ? 3 : 1;
    });
    return n;
  }

  function render() {
    var term = q.value.trim().toLowerCase();
    var ns = nsSel.value;
    var out = [];
    var total = 0;
    for (var i = 0; i < items.length; i++) {
      var it = items[i];
      if (ns && it.ns !== ns) continue;
      if (term && it.fn.toLowerCase().indexOf(term) < 0 && it.hash.toLowerCase().indexOf(term) < 0) continue;
      total++;
      if (out.length < LIMIT) out.push(it);
    }
    hint.textContent = total + (total === 1 ? " result" : " results") +
      (total > LIMIT ? " (showing " + LIMIT + ")" : "");
    var frag = document.createDocumentFragment();
    out.forEach(function (it) {
      var li = document.createElement("li");
      li.dataset.fn = it.fn;
      var marks = [];
      if (it.sig || it.sigc) marks.push("+");
      if (it.x) marks.push("x");
      li.innerHTML = "<span class=dot>" + marks.join("") + "</span>" +
        "<span class=nm>" + esc(it.fn) + "</span><span class=hs>" + esc(it.hash) + "</span>";
      frag.appendChild(li);
    });
    list.innerHTML = "";
    list.appendChild(frag);
  }

  function show(fn) {
    var it = null;
    for (var i = 0; i < items.length; i++) if (items[i].fn === fn) { it = items[i]; break; }
    if (!it) { detail.innerHTML = "<div class=empty><h2>Not found</h2></div>"; return; }
    var lis = list.children;
    for (var k = 0; k < lis.length; k++) lis[k].classList.toggle("on", lis[k].dataset.fn === fn);

    var short = it.fn.split("::")[1];
    var sigText = it.sig || it.sigc;
    var ret = "";
    if (sigText && sigText.indexOf("->") >= 0) ret = sigText.split("->")[1].trim();

    var html = "<div class=ns-tag>" + esc(it.ns) + "</div>" +
      "<h1>" + esc(short) + "</h1>" +
      "<dl>" +
      "<dt>Native</dt><dd>" + esc(it.fn) + "</dd>" +
      "<dt>Hash (64-bit)</dt><dd>" + esc(it.hash) + "</dd>" +
      "<dt>Handler RVA</dt><dd>" + esc(it.rva) + "</dd>";

    if (sigText) {
      html += "<dt>Returns</dt><dd>" + esc(ret || "void") + "</dd>";
      if (it.conf) html += "<dt>Confidence</dt><dd>" + esc(it.conf) + "</dd>";
      if (it.src) html += "<dt>Source</dt><dd>" + esc(it.src) + "</dd>";
    } else {
      html += "<dt>Signature</dt><dd>not documented</dd>";
    }
    html += "</dl>";

    if (sigText) {
      html += "<h3>Signature</h3><pre>" + esc(sigText) + "</pre>";
      html += "<div class=noteok><strong>Disassembly-derived.</strong> " +
        "Transcribed from VISE handler analysis. Types are inferred from " +
        "instruction usage, not from an official header. Confirm behaviour in game.</div>";
    } else {
      html += "<div class=note><strong>No signature.</strong> Argument count and types " +
        "have not been verified for this function. Validate in game before trusting the call.</div>";
    }

    if (it.x || it.ev) {
      html += "<h3>Independent checks</h3>";
      if (it.x) {
        var xc = cells(sigText);
        var verdict = "";
        if (xc !== null && it.x.a !== null && it.x.a !== undefined) {
          verdict = xc === it.x.a
            ? "<span class=ok>matches the signature (" + xc + " cells)</span>"
            : "<span class=bad>differs: signature uses " + xc + " cells</span>";
        }
        html += "<p class=chk><b>ScriptHook VI</b> (same build, CC BY 4.0): " +
          esc(it.x.a) + " argument cells" +
          (it.x.c ? ", tier <code>" + esc(it.x.c) + "</code>" : "") + " " + verdict + "</p>";
      }
      if (it.ev) {
        html += "<p class=chk><b>VISE deep RE</b>: " + esc(it.ev.a) + " argument cells, " +
          esc(it.ev.r) + " return cells, confidence <code>" + esc(it.ev.c) + "</code>" +
          (it.ev.n ? ", proposed name <code>" + esc(it.ev.n) + "</code>" : "") + "</p>";
      }
    }

    html += "<h3>Luau call (VISE runtime)</h3>" +
      "<pre>" + esc("local r = " + it.ns + "." + short + "(...)") + "</pre>";

    detail.innerHTML = html;
    location.hash = encodeURIComponent(fn);
    current = fn;
  }

  list.addEventListener("click", function (e) {
    var li = e.target.closest("li");
    if (li) show(li.dataset.fn);
  });
  q.addEventListener("input", render);
  nsSel.addEventListener("change", render);
  window.addEventListener("hashchange", function () {
    var h = decodeURIComponent(location.hash.slice(1));
    if (h && h !== current) show(h);
  });

  render();
  var initial = decodeURIComponent(location.hash.slice(1));
  if (initial) show(initial);
})();
