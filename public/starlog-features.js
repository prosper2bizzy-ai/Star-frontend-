/* Starlog feature additions. Keeps the existing pages and only mounts new sections. */
(function () {
  if (window.__starlogFeatures) return;
  window.__starlogFeatures = true;

  var mounted = false;

  function pageName() {
    var file = (location.pathname.split("/").pop() || "index.html").toLowerCase();
    return file || "index.html";
  }

  function el(html) {
    var wrap = document.createElement("div");
    wrap.innerHTML = html.trim();
    return wrap.firstElementChild;
  }

  function insertAfter(node, html) {
    var child = el(html);
    if (node && node.parentNode) node.parentNode.insertBefore(child, node.nextSibling);
    return child;
  }

  function money(n) {
    return typeof formatNaira === "function" ? formatNaira(n) : "₦" + Number(n || 0).toLocaleString();
  }

  function businesses() {
    return Store.read("businesses", []) || [];
  }
  function saveBusinesses(list) {
    Store.write("businesses", list);
  }
  function serviceOrders() {
    return Store.read("serviceOrders", []) || [];
  }
  function saveServiceOrders(list) {
    Store.write("serviceOrders", list);
  }

  function servicesHtml() {
    var items = [
      ["Graphics Design", "market.html", "#7c3aed"],
      ["Web Design", "web.html", "#2563eb"],
      ["Video Creation/Editing", "video.html", "#db2777"],
      ["Email Design", "email.html", "#0d9488"],
      ["Digital Products", "digital.html", "#d97706"],
    ];
    return (
      '<section class="mt-4 reveal in" data-services>' +
      '<h2 class="section-title">Which services are you looking for</h2>' +
      '<div class="service-grid mt-2">' +
      items.map(function (item) {
        return '<a class="service-btn" style="--svc:' + item[2] + '" href="' + item[1] + '">' + item[0] + "</a>";
      }).join("") +
      "</div></section>"
    );
  }

  function growHtml() {
    return (
      '<section class="surface grow mt-4 reveal in" data-grow>' +
      '<h2>Grow your business</h2>' +
      '<p class="mt-1">Create and grow your business, get websites/apps, logos, flyers and video adverts for your business with Starlog</p>' +
      '<a class="btn btn-gold mt-2" href="business.html">Create business</a>' +
      "</section>"
    );
  }

  var SAMPLE_ADS = [
    { title: "Starlog design market", image_url: "", target_url: "market.html", tint: "#1d4ed8" },
    { title: "Build with Starlog", image_url: "", target_url: "web.html", tint: "#0f766e" },
  ];

  async function loadAds() {
    try {
      var res = await fetch(STARLOG_CONFIG.apiBaseUrl.replace(/\/$/, "") + "/api/advertisements");
      if (!res.ok) throw new Error("ads");
      var data = await res.json();
      return Array.isArray(data) ? data : [];
    } catch (_) {
      return SAMPLE_ADS;
    }
  }

  async function renderAds(host) {
    var ads = await loadAds();
    if (!ads.length) {
      host.innerHTML = '<div class="hp-head"><h2 class="section-title">Advertisements</h2><p class="muted small">Promotions will appear here.</p></div>';
      return;
    }
    host.innerHTML =
      '<div class="hp-head"><h2 class="section-title">Advertisements</h2><p class="muted small">Sites picked for you by Starlog</p></div>' +
      '<div class="hp"><div class="hp-track">' +
      ads.map(function (ad, i) {
        var media = ad.image_url
          ? '<img src="' + ad.image_url + '" alt="' + (ad.title || "Advertisement") + '" />'
          : '<div class="hp-placeholder" style="background:linear-gradient(135deg,' + (ad.tint || "#1e3a8a") + ',#0f172a);color:#fff"><span>' + (ad.title || "Visit site") + "</span></div>";
        var href = ad.target_url || "#";
        return (
          '<article class="hp-slide"><div class="hp-media">' + media + "</div>" +
          '<div class="hp-body"><span class="tag">Sponsored</span><h3>' + (ad.title || "Visit site") + "</h3>" +
          '<p class="muted small">Open this website in a new tab.</p>' +
          '<a class="btn btn-primary mt-2" href="' + href + '" target="_blank" rel="noopener">Visit Site</a></div></article>'
        );
      }).join("") +
      '</div><button class="hp-nav prev" type="button" aria-label="Previous advertisement">‹</button>' +
      '<button class="hp-nav next" type="button" aria-label="Next advertisement">›</button>' +
      '<div class="hp-foot"><span class="hp-count"><span data-ad-index>1</span> / ' + ads.length + '</span><div class="hp-dots">' +
      ads.map(function (_, i) { return '<button class="hp-dot' + (i === 0 ? " active" : "") + '" type="button" data-ad-dot="' + i + '"></button>'; }).join("") +
      "</div></div></div>";
    wireSlider(host, ads.length, "data-ad-dot", "data-ad-index");
  }

  function wireSlider(host, count, dotAttr, labelAttr) {
    var track = host.querySelector(".hp-track");
    if (!track || count < 1) return;
    var dots = host.querySelectorAll("[" + dotAttr + "]");
    var label = host.querySelector("[" + labelAttr + "]");
    var index = 0;
    function go(next) {
      index = (next + count) % count;
      var slide = track.children[index];
      if (slide) track.scrollTo({ left: slide.offsetLeft - track.offsetLeft, behavior: "smooth" });
      if (label) label.textContent = String(index + 1);
      dots.forEach(function (d, i) { d.classList.toggle("active", i === index); });
    }
    var prev = host.querySelector(".hp-nav.prev");
    var next = host.querySelector(".hp-nav.next");
    if (prev) prev.addEventListener("click", function () { go(index - 1); });
    if (next) next.addEventListener("click", function () { go(index + 1); });
    dots.forEach(function (d) { d.addEventListener("click", function () { go(Number(d.getAttribute(dotAttr))); }); });
  }

  function mountMarketing() {
    var name = pageName();
    var homeLike = name === "index.html" || name === "landing.html" || name === "home.html" || name === "";
    var market = name === "market.html";
    if (!homeLike && !market) return;
    var wrap = document.querySelector("main .wrap.page, main.wrap.page, main .wrap, main");
    if (!wrap || document.querySelector("[data-services]")) return;
    var anchor = wrap.querySelector(".earn, header, section");
    var services = servicesHtml();
    if (anchor) insertAfter(anchor, services);
    else wrap.insertAdjacentHTML("afterbegin", services);
    if (homeLike && !document.querySelector("[data-grow]")) {
      var afterServices = document.querySelector("[data-services]");
      insertAfter(afterServices, growHtml());
    }
    if (!document.querySelector("[data-ads]")) {
      var hot = document.querySelector("[data-hotpicks]");
      var adsHost = el('<section class="mt-4 reveal in" data-ads></section>');
      if (hot && hot.parentNode) hot.parentNode.insertBefore(adsHost, hot.nextSibling);
      else if (document.querySelector("[data-grow]")) insertAfter(document.querySelector("[data-grow]"), adsHost.outerHTML);
      else wrap.appendChild(adsHost);
      renderAds(document.querySelector("[data-ads]"));
    }
    if (market) {
      var header = document.querySelector("main header .row, main header");
      if (header && !header.querySelector("[data-create-business]")) {
        var link = document.createElement("a");
        link.className = "btn btn-outline";
        link.href = "business.html";
        link.textContent = "Create business";
        link.setAttribute("data-create-business", "1");
        header.appendChild(link);
      }
    }
  }

  function mountDashboard() {
    if (pageName() !== "dashboard.html") return;
    var actions = document.querySelector("main .surface .row .row + .row, main .surface .row");
    if (actions && !document.querySelector("[data-create-business]")) {
      var link = document.createElement("a");
      link.className = "btn btn-outline";
      link.href = "business.html";
      link.textContent = "Create business";
      link.setAttribute("data-create-business", "1");
      var slot = actions.querySelector(".row") ? actions : actions;
      var buttonRow = document.querySelector("main .surface .row div.row");
      (buttonRow || actions).appendChild(link);
    }
    if (!document.querySelector("[data-deliverables]")) {
      var community = document.querySelector("[data-community]");
      var block =
        '<section class="surface mt-4 reveal in" id="deliverables" data-deliverables style="scroll-margin-top:90px">' +
        '<div class="section-title"><h2>Deliverables</h2><a class="small" href="business.html">Business files</a></div>' +
        '<p class="muted small">Completed websites, videos, email designs and graphics for your orders are returned here.</p>' +
        '<ul class="list mt-2" data-deliverable-list></ul></section>';
      if (community) community.insertAdjacentHTML("beforebegin", block);
      else document.querySelector("main").insertAdjacentHTML("beforeend", block);
    }
    renderDeliverables();
    maybeReferralModal();
  }

  function renderDeliverables() {
    var host = document.querySelector("[data-deliverable-list]");
    if (!host) return;
    var rows = serviceOrders();
    if (!rows.length) {
      host.innerHTML = '<li><p class="muted small">No service orders yet. Start from Web Design, Video, Email or the Market.</p></li>';
      return;
    }
    host.innerHTML = rows.map(function (row) {
      var delivery = row.deliveryUrl
        ? '<a class="btn btn-primary btn-sm" href="' + row.deliveryUrl + '" target="_blank" rel="noopener">Open delivery</a>'
        : '<span class="badge badge-gold">' + (row.status || "Pending") + "</span>";
      return "<li><div><p class=\"bold\">" + escapeText(row.title) + "</p><p class=\"muted small\">" + escapeText(row.service) + " · " + money(row.price) + "</p></div>" + delivery + "</li>";
    }).join("");
  }

  function escapeText(value) {
    return String(value == null ? "" : value).replace(/[&<>"']/g, function (c) {
      return { "&": "&", "<": "<", ">": ">", '"': """, "'": "&#39;" }[c];
    });
  }

  function maybeReferralModal() {
    var flag = Store.read("referralWelcome", "");
    var forced = query("welcome") === "referral";
    if (flag !== "pending" && !forced) return;
    if (document.getElementById("referralWelcome")) return;
    var modal = el(
      '<div class="modal-backdrop open" id="referralWelcome">' +
      '<div class="modal center" role="dialog" aria-modal="true" aria-labelledby="congratsTitle">' +
      '<div class="trophy" aria-hidden="true"><svg viewBox="0 0 96 96"><defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1"><stop stop-color="#fde68a"/><stop offset="1" stop-color="#f59e0b"/></linearGradient></defs>' +
      '<path fill="url(#g)" d="M28 18h40v8c0 14-8 24-20 26-12-2-20-12-20-26v-8z"/><path fill="#fbbf24" d="M24 20h-8c0 12 8 18 16 18-2-6-4-12-8-18zm56 0c-4 6-6 12-8 18 8 0 16-6 16-18h-8z"/><rect x="42" y="52" width="12" height="14" rx="2" fill="#d97706"/><rect x="32" y="66" width="32" height="8" rx="3" fill="#92400e"/></svg></div>' +
      '<h2 id="congratsTitle">Congratulations</h2>' +
      '<p class="mt-2">You were referred by another user so you\'ll have 8% discount on your first design purchase, purchase now to claim it.</p>' +
      '<button class="btn btn-primary btn-block btn-lg mt-3" type="button" id="referralGotIt">Got it</button>' +
      "</div></div>"
    );
    document.body.appendChild(modal);
    document.getElementById("referralGotIt").addEventListener("click", function () {
      Store.write("referralWelcome", "seen");
      modal.classList.remove("open");
      modal.remove();
    });
  }

  async function publishServiceOrder(order) {
    var list = serviceOrders();
    list.unshift(order);
    saveServiceOrders(list);
    try {
      if (typeof sbUser === "function" && await sbUser()) {
        await apiFetch("/api/service-requests", {
          method: "POST",
          body: JSON.stringify({
            service_type: order.serviceType,
            title: order.title,
            description: order.description,
            business_id: /^[0-9a-f-]{36}$/i.test(order.businessId || "") ? order.businessId : null,
            request_data: order.details || {},
          }),
        });
      }
    } catch (_) { /* saved locally; dashboard still shows it */ }
    toast("Order saved. Starlog will send the finished work to your dashboard.", "success");
    setTimeout(function () { location.href = "dashboard.html#deliverables"; }, 600);
  }

  function businessOptions(selected) {
    var rows = businesses();
    var html = '<option value="">No business yet</option>' + rows.map(function (b) {
      return '<option value="' + b.id + '"' + (b.id === selected ? " selected" : "") + ">" + escapeText(b.name) + "</option>";
    }).join("");
    return html + '<option value="__new">+ Create a business</option>';
  }

  function wizardShell(title, intro) {
    var main = document.querySelector("[data-wizard]");
    if (!main) return null;
    main.innerHTML =
      '<section class="surface"><p class="muted small">' + intro + "</p><h1 class=\"mt-1\" style=\"font-size:28px\">" + title + "</h1>" +
      '<div class="steps mt-3" data-step-pills></div><div data-step-body></div></section>';
    return main;
  }

  function choiceButtons(options) {
    return '<div class="choice-grid">' + options.map(function (opt, i) {
      var note = opt.note ? '<span class="muted small">' + opt.note + "</span>" : "";
      return '<button type="button" class="choice" data-choice="' + i + '"><strong>' + opt.label + "</strong>" + note + "</button>";
    }).join("") + "</div>";
  }

  function mountWeb() {
    if (pageName() !== "web.html") return;
    var root = wizardShell("Web design order", "Tell Starlog what to build. Pricing follows the build method you choose.");
    if (!root) return;
    var state = { step: 0, platform: "", appType: "", phase: "", category: "", method: "", brief: "", businessId: "" };
    var methods = [
      { label: "AI only", note: "Expected time: 36 hours | 78% accuracy", price: STARLOG_CONFIG.webPrices["AI only"] },
      { label: "AI + Programmer", note: "Expected time: 3–4 days | 92% accuracy", price: STARLOG_CONFIG.webPrices["AI + Programmer"] },
      { label: "Programmers", note: "Expected time: 2–3 weeks | 98% accuracy", price: STARLOG_CONFIG.webPrices["Programmers"] },
      { label: "WordPress", note: "Expected time: 2–3 weeks", price: STARLOG_CONFIG.webPrices["WordPress"] },
    ];
    var steps = [
      { title: "Do you want an app or a website?", options: [{ label: "App" }, { label: "Website" }], key: "platform" },
      { title: "Which type of app do you want?", options: [{ label: "Android app" }, { label: "iOS app" }, { label: "Desktop app" }], key: "appType", when: function () { return state.platform === "App"; } },
      { title: "Which phase do you want to build?", options: [{ label: "Frontend only" }, { label: "Backend only" }, { label: "Database" }, { label: "UI/UX design" }, { label: "Full Stack" }], key: "phase" },
      { title: "Which kind of app/website do you want?", options: [{ label: "Business website" }, { label: "E-commerce" }, { label: "Online banking" }], key: "category" },
      { title: "How do you wish to build your app?", options: methods, key: "method" },
    ];
    function visibleSteps() {
      return steps.filter(function (s) { return !s.when || s.when(); });
    }
    function paint() {
      var list = visibleSteps();
      if (state.step >= list.length) return paintCheckout(list);
      var step = list[state.step];
      root.querySelector("[data-step-pills]").innerHTML = list.map(function (s, i) {
        return '<span class="step-pill' + (i === state.step ? " on" : "") + '">' + (i + 1) + "</span>";
      }).join("") + '<span class="step-pill">Pay</span>';
      root.querySelector("[data-step-body]").innerHTML =
        "<h2 style=\"font-size:20px\">" + step.title + "</h2>" + choiceButtons(step.options) +
        '<div class="wizard-actions">' + (state.step ? '<button class="btn btn-outline" type="button" data-back>Back</button>' : "") + "</div>";
      root.querySelectorAll("[data-choice]").forEach(function (btn) {
        btn.addEventListener("click", function () {
          state[step.key] = step.options[Number(btn.getAttribute("data-choice"))].label;
          state.step += 1;
          paint();
        });
      });
      var back = root.querySelector("[data-back]");
      if (back) back.addEventListener("click", function () { state.step = Math.max(0, state.step - 1); paint(); });
    }
    function paintCheckout() {
      var method = methods.find(function (m) { return m.label === state.method; }) || methods[0];
      root.querySelector("[data-step-pills]").innerHTML = '<span class="step-pill on">Checkout</span>';
      root.querySelector("[data-step-body]").innerHTML =
        "<h2 style=\"font-size:20px\">Checkout & order</h2>" +
        '<div class="meta mt-2"><div><span class="muted">Platform</span><strong>' + escapeText(state.platform) + "</strong></div>" +
        (state.platform === "App" ? '<div><span class="muted">App type</span><strong>' + escapeText(state.appType) + "</strong></div>" : "") +
        '<div><span class="muted">Phase</span><strong>' + escapeText(state.phase) + "</strong></div>" +
        '<div><span class="muted">Category</span><strong>' + escapeText(state.category) + "</strong></div>" +
        '<div><span class="muted">Build method</span><strong>' + escapeText(state.method) + "</strong></div>" +
        '<div><span class="muted">Price</span><strong class="price">' + money(method.price) + "</strong></div></div>" +
        '<label class="label mt-3" for="biz">Attach to a business</label><select class="select" id="biz">' + businessOptions("") + "</select>" +
        '<label class="label mt-2" for="brief">Describe your project</label><textarea class="textarea" id="brief" placeholder="What should this website or app do?"></textarea>' +
        '<div class="wizard-actions"><button class="btn btn-outline" type="button" data-back>Back</button><button class="btn btn-primary" type="button" data-pay>Continue to payment</button></div>';
      root.querySelector("[data-back]").addEventListener("click", function () { state.step = visibleSteps().length - 1; paint(); });
      root.querySelector("[data-pay]").addEventListener("click", function () {
        var brief = document.getElementById("brief").value.trim();
        if (brief.length < 8) { toast("Describe the project before paying.", "error"); return; }
        var biz = document.getElementById("biz").value;
        if (biz === "__new") { location.href = "business.html"; return; }
        publishServiceOrder({
          id: "web-" + Date.now(),
          service: "Web design",
          serviceType: "web",
          title: state.platform + " · " + state.category,
          description: brief,
          price: method.price,
          status: "Pending",
          businessId: biz || null,
          details: state,
          createdAt: new Date().toISOString(),
        });
      });
    }
    paint();
  }

  function mountSimpleWizard(kind) {
    if (pageName() !== kind.file) return;
    var root = wizardShell(kind.title, kind.intro);
    if (!root) return;
    var state = { step: 0 };
    function paint() {
      if (state.step >= kind.steps.length) return paintPay();
      var step = kind.steps[state.step];
      root.querySelector("[data-step-pills]").innerHTML = kind.steps.map(function (_, i) {
        return '<span class="step-pill' + (i === state.step ? " on" : "") + '">' + (i + 1) + "</span>";
      }).join("") + '<span class="step-pill">Pay</span>';
      var field = step.field
        ? '<label class="label mt-2" for="stepField">' + step.field + '</label><textarea class="textarea" id="stepField" placeholder="' + (step.placeholder || "") + '"></textarea>'
        : choiceButtons(step.options);
      root.querySelector("[data-step-body]").innerHTML = "<h2 style=\"font-size:20px\">" + step.title + "</h2>" + field +
        '<div class="wizard-actions">' + (state.step ? '<button class="btn btn-outline" type="button" data-back>Back</button>' : "") +
        (step.field ? '<button class="btn btn-primary" type="button" data-next>Next</button>' : "") + "</div>" +
        (step.upload ? '<div class="mt-3"><label class="label">Reference pictures</label><button class="round-btn" type="button" id="addPics" aria-label="Upload reference pictures">' + ICONS.plus + '</button><input id="pics" type="file" accept="image/*" multiple hidden><div class="thumbs mt-2" id="thumbs"></div></div>' : "");
      if (!step.field) {
        root.querySelectorAll("[data-choice]").forEach(function (btn) {
          btn.addEventListener("click", function () {
            state[step.key] = step.options[Number(btn.getAttribute("data-choice"))].label;
            state.step += 1;
            paint();
          });
        });
      }
      var next = root.querySelector("[data-next]");
      if (next) next.addEventListener("click", function () {
        var value = document.getElementById("stepField").value.trim();
        if (value.length < 3) { toast("Please add a short description.", "error"); return; }
        state[step.key] = value;
        state.step += 1;
        paint();
      });
      var back = root.querySelector("[data-back]");
      if (back) back.addEventListener("click", function () { state.step = Math.max(0, state.step - 1); paint(); });
    }
    function paintPay() {
      root.querySelector("[data-step-pills]").innerHTML = '<span class="step-pill on">Payment</span>';
      var summary = kind.steps.map(function (s) {
        return "<div><span class=\"muted\">" + escapeText(s.title) + "</span><strong>" + escapeText(state[s.key] || "") + "</strong></div>";
      }).join("");
      root.querySelector("[data-step-body]").innerHTML =
        "<h2 style=\"font-size:20px\">Payment</h2><div class=\"meta mt-2\">" + summary +
        '<div><span class="muted">Price</span><strong class="price">' + money(kind.price) + "</strong></div></div>" +
        '<label class="label mt-3">Business</label><select class="select" id="biz">' + businessOptions("") + "</select>" +
        (kind.extraField ? '<label class="label mt-2" for="extra">' + kind.extraField + '</label><textarea class="textarea" id="extra" placeholder="' + (kind.placeholder || "") + '"></textarea><button class="round-btn mt-2" type="button" id="addPics" aria-label="Upload reference pictures">' + ICONS.plus + '</button><input id="pics" type="file" accept="image/*" multiple hidden><div class="thumbs mt-2" id="thumbs"></div>' : "") +
        '<div class="wizard-actions"><button class="btn btn-outline" type="button" data-back>Back</button><button class="btn btn-primary" type="button" data-pay>Pay now</button></div>';
      wirePics(root);
      root.querySelector("[data-back]").addEventListener("click", function () { state.step = kind.steps.length - 1; paint(); });
      root.querySelector("[data-pay]").addEventListener("click", function () {
        if (kind.extraField) {
          var extra = document.getElementById("extra").value.trim();
          if (extra.length < 3) { toast("Add a description before payment.", "error"); return; }
          state.details = extra;
        }
        var biz = document.getElementById("biz").value;
        if (biz === "__new") { location.href = "business.html"; return; }
        publishServiceOrder({
          id: kind.serviceType + "-" + Date.now(),
          service: kind.service,
          serviceType: kind.serviceType,
          title: kind.orderTitle(state),
          description: state.details || state.purpose || state.style || "",
          price: kind.price,
          status: "Pending",
          businessId: biz || null,
          details: state,
          createdAt: new Date().toISOString(),
        });
      });
    }
    paint();
  }

  function wirePics(root) {
    var add = root.querySelector("#addPics");
    var input = root.querySelector("#pics");
    if (!add || !input) return;
    add.addEventListener("click", function () { input.click(); });
    input.addEventListener("change", function () {
      var thumbs = root.querySelector("#thumbs");
      thumbs.innerHTML = Array.from(input.files || []).slice(0, 6).map(function (file) {
        return '<span class="thumb"><img alt="" src="' + URL.createObjectURL(file) + '"></span>';
      }).join("");
    });
  }

  function mountVideo() {
    mountSimpleWizard({
      file: "video.html",
      title: "Video creation / editing",
      intro: "Choose a style and a purpose, then describe the video.",
      service: "Video",
      serviceType: "video",
      price: STARLOG_CONFIG.videoPrice,
      orderTitle: function (s) { return (s.style || "Video") + " · " + (s.purpose || ""); },
      steps: [
        { title: "Which kind of video do you want?", key: "style", options: [{ label: "Cartoon" }, { label: "Anime" }, { label: "Human Graphics" }] },
        { title: "For what purpose?", key: "purpose", options: [{ label: "Advert" }, { label: "Short reels / AI story" }, { label: "Social media post (CapCut)" }] },
        { title: "Project details", key: "details", field: "Describe your video", placeholder: "Describe your video and upload your reference pictures", upload: true },
      ],
    });
  }

  function mountEmail() {
    mountSimpleWizard({
      file: "email.html",
      title: "Email design",
      intro: "Tell Starlog what the email is for, then check out.",
      service: "Email design",
      serviceType: "email",
      price: STARLOG_CONFIG.emailPrice,
      extraField: "Reference notes",
      placeholder: "Add any reference notes or paste copy",
      orderTitle: function (s) { return "Email · " + (s.purpose || "Design"); },
      steps: [
        { title: "What is the purpose of your email?", key: "purpose", field: "Purpose", placeholder: "For example: product launch announcement" },
      ],
    });
  }

  async function loadProducts() {
    try {
      var res = await fetch(STARLOG_CONFIG.apiBaseUrl.replace(/\/$/, "") + "/api/digital-products");
      if (!res.ok) throw new Error("products");
      var data = await res.json();
      return Array.isArray(data) ? data : [];
    } catch (_) {
      return [
        { title: "Creator starter kit", url: "https://selar.co", image_url: "" },
        { title: "Social media planner", url: "https://selar.co", image_url: "" },
      ];
    }
  }

  async function mountDigital() {
    if (pageName() !== "digital.html") return;
    var host = document.querySelector("[data-products]");
    if (!host) return;
    var products = await loadProducts();
    if (!products.length) {
      host.innerHTML = '<div class="surface center"><p class="bold">No digital products yet</p><p class="muted small mt-1">Starlog Admin can add affiliate products and they will show up here.</p></div>';
      return;
    }
    host.innerHTML = '<div class="product-grid">' + products.map(function (p) {
      var media = p.image_url
        ? '<img src="' + p.image_url + '" alt="' + escapeText(p.title) + '">'
        : '<div class="product-fallback">' + escapeText(p.title || "Product") + "</div>";
      return '<article class="product-card">' + media + '<div class="body"><h3>' + escapeText(p.title || "Digital product") + '</h3>' +
        '<a class="btn btn-primary" href="' + (p.url || "#") + '" target="_blank" rel="noopener">View Product</a></div></article>';
    }).join("") + "</div>";
  }

  function mountBusiness() {
    if (pageName() !== "business.html") return;
    var host = document.querySelector("[data-business]");
    if (!host) return;
    var openId = query("id");
    function paint() {
      var rows = businesses();
      if (openId) {
        var biz = rows.find(function (b) { return b.id === openId; });
        if (!biz) { host.innerHTML = '<p class="muted">That business was not found. <a href="business.html">Back</a></p>'; return; }
        var assets = (biz.assets || []).concat(serviceOrders().filter(function (o) { return o.businessId === biz.id; }).map(function (o) {
          return { kind: o.service, title: o.title, url: o.deliveryUrl || "", status: o.status };
        }));
        host.innerHTML =
          '<p class="muted small"><a href="business.html">Your business</a></p><h1 class="mt-1" style="font-size:28px">' + escapeText(biz.name) + "</h1>" +
          '<p class="muted mt-1">' + escapeText(biz.description || "") + "</p>" +
          '<div class="asset-grid mt-3">' + (assets.length ? assets.map(function (a) {
            var action = a.url ? '<a class="btn btn-primary btn-sm" href="' + a.url + '" target="_blank" rel="noopener">Open</a>' : '<span class="badge badge-gold">' + escapeText(a.status || "Saved") + "</span>";
            return '<div class="asset"><div><p class="bold">' + escapeText(a.title) + '</p><p class="muted small">' + escapeText(a.kind) + "</p></div>" + action + "</div>";
          }).join("") : '<p class="muted small">No videos, website links, graphics or email designs stored yet. Order a service and attach this business.</p>') + "</div>";
        return;
      }
      host.innerHTML =
        '<h1 style="font-size:28px">Your business</h1><p class="muted mt-1">Create a business, then order designs, websites, videos and emails into it.</p>' +
        '<form class="surface mt-3" id="bizForm"><div class="field"><label class="label" for="bizName">Business name</label><input class="input" id="bizName" required maxlength="80"></div>' +
        '<div class="field"><label class="label" for="bizDesc">Description</label><textarea class="textarea" id="bizDesc" maxlength="400"></textarea></div>' +
        '<button class="btn btn-primary" type="submit">Create business</button></form>' +
        '<div class="biz-list mt-3">' + (rows.length ? rows.map(function (b) {
          return '<a class="surface biz-card" href="business.html?id=' + encodeURIComponent(b.id) + '"><strong>' + escapeText(b.name) + '</strong><p class="muted small mt-1">' + escapeText(b.description || "Open workspace") + "</p></a>";
        }).join("") : '<p class="muted small">You have not created a business yet.</p>') + "</div>";
      document.getElementById("bizForm").addEventListener("submit", async function (e) {
        e.preventDefault();
        var name = document.getElementById("bizName").value.trim();
        var description = document.getElementById("bizDesc").value.trim();
        if (name.length < 2) { toast("Enter a business name.", "error"); return; }
        var biz = { id: "biz-" + Date.now(), name: name, description: description, assets: [], createdAt: new Date().toISOString() };
        var list = businesses();
        list.unshift(biz);
        saveBusinesses(list);
        try {
          if (typeof sbUser === "function" && await sbUser()) {
            await apiFetch("/api/businesses", { method: "POST", body: JSON.stringify({ name: name, description: description }) });
          }
        } catch (_) {}
        toast("Business created.", "success");
        location.href = "business.html?id=" + encodeURIComponent(biz.id);
      });
    }
    paint();
  }

  window.mountStarlogFeatures = function () {
    if (mounted) return;
    mounted = true;
    mountMarketing();
    mountDashboard();
    mountWeb();
    mountVideo();
    mountEmail();
    mountDigital();
    mountBusiness();
  };
})();
