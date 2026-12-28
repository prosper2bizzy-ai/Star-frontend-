/* Sterling — Starlog's assistant. Answers from docs.html, with the backend when it is available. */
(() => {
  if (window.__starlogAssistantLoaded) return;
  window.__starlogAssistantLoaded = true;
  const apiBase = (window.STARLOG_CONFIG?.apiBaseUrl || window.STARLOG_API_BASE || 'https://starlog-backend.onrender.com').replace(/\/$/, '');
  const style = document.createElement('style');
  style.textContent = `
  #starlog-ai-panel{position:fixed;right:16px;bottom:132px;width:min(380px,calc(100vw - 28px));height:min(540px,calc(100vh - 160px));z-index:46;background:#fff;color:#202532;border:1px solid #e5e7eb;border-radius:18px;box-shadow:0 16px 55px #0003;display:none;overflow:hidden;font:14px Inter,system-ui}
  #starlog-ai-panel.open{display:flex;flex-direction:column}#starlog-ai-head{padding:15px 17px;background:#171c2b;color:#fff;display:flex;justify-content:space-between;align-items:center}#starlog-ai-head small{display:block;opacity:.75;margin-top:3px}#starlog-ai-close{border:0;background:transparent;color:#fff;font-size:24px;cursor:pointer}
  #starlog-ai-messages{padding:14px;overflow:auto;flex:1;background:#f8f9fc} .starlog-ai-msg{white-space:pre-wrap;overflow-wrap:anywhere;max-width:90%;padding:10px 12px;border-radius:13px;margin:0 0 10px;line-height:1.5}.starlog-ai-msg.bot{background:#fff;border:1px solid #e8eaf0}.starlog-ai-msg.user{background:#e7edff;margin-left:auto}
  #starlog-ai-form{display:flex;gap:8px;padding:11px;border-top:1px solid #eee}#starlog-ai-input{min-width:0;flex:1;border:1px solid #d8dce5;border-radius:10px;padding:11px;font:14px inherit}#starlog-ai-send{border:0;border-radius:10px;background:#171c2b;color:white;padding:0 15px;font-weight:600;cursor:pointer}#starlog-ai-send:disabled{opacity:.5;cursor:wait}`;
  document.head.appendChild(style);
  const panel = document.createElement('section');
  panel.id = 'starlog-ai-panel';
  panel.setAttribute('aria-label', 'Sterling');
  panel.innerHTML = `<header id="starlog-ai-head"><div><strong>Sterling</strong><small>Starlog assistant · answers from the docs</small></div><button id="starlog-ai-close" type="button" aria-label="Close">×</button></header><div id="starlog-ai-messages" aria-live="polite"><div class="starlog-ai-msg bot">Hi, I'm Sterling. Ask me about Starlog — designs, websites, videos, emails, digital products, businesses or referrals.</div></div><form id="starlog-ai-form"><input id="starlog-ai-input" maxlength="4000" placeholder="Ask Sterling…" autocomplete="off" required><button id="starlog-ai-send" type="submit">Send</button></form>`;
  document.body.appendChild(panel);
  const messages = panel.querySelector('#starlog-ai-messages');
  const input = panel.querySelector('#starlog-ai-input');
  const send = panel.querySelector('#starlog-ai-send');
  const history = [];
  let docsText = '';

  function add(text, who) {
    const el = document.createElement('div');
    el.className = 'starlog-ai-msg ' + who;
    el.textContent = text;
    messages.appendChild(el);
    messages.scrollTop = messages.scrollHeight;
  }

  async function docsKnowledge() {
    if (docsText) return docsText;
    try {
      const response = await fetch('docs.html');
      const html = await response.text();
      const holder = document.createElement('div');
      holder.innerHTML = html;
      docsText = (holder.innerText || '').replace(/\s+\n/g, '\n').trim();
    } catch (_) {
      docsText = '';
    }
    return docsText;
  }

  function localAnswer(message, docs) {
    const text = message.trim();
    if (/^(hi|hello|hey|good\s+(morning|afternoon|evening)|howdy)\b/i.test(text)) {
      return "Hello! I'm Sterling. I can help with Starlog designs, web and video orders, email design, digital products, businesses and the referral discount.";
    }
    if (!docs) return "I couldn't read the Starlog documentation just now. Please try again in a moment.";
    const words = text.toLowerCase().split(/[^a-z0-9₦]+/).filter((w) => w.length > 2);
    const chunks = docs.split(/\n{2,}/).map((c) => c.trim()).filter((c) => c.length > 40);
    let best = '';
    let score = 0;
    chunks.forEach((chunk) => {
      const hay = chunk.toLowerCase();
      const hit = words.reduce((n, w) => n + (hay.includes(w) ? 1 : 0), 0);
      if (hit > score) { score = hit; best = chunk; }
    });
    if (score < 1) return "That isn't specified in the current Starlog documentation. I can help with services, prices, orders, referrals, businesses and how to contact Starlog.";
    return best.slice(0, 900);
  }

  window.openSterling = function () {
    panel.classList.add('open');
    input.focus();
  };
  window.closeSterling = function () { panel.classList.remove('open'); };
  panel.querySelector('#starlog-ai-close').addEventListener('click', () => panel.classList.remove('open'));
  panel.querySelector('#starlog-ai-form').addEventListener('submit', async (e) => {
    e.preventDefault();
    const message = input.value.trim();
    if (!message) return;
    input.value = '';
    add(message, 'user');
    send.disabled = true;
    send.textContent = '…';
    try {
      let answer = '';
      try {
        const session = (typeof SB !== 'undefined' && SB.auth) ? (await SB.auth.getSession()).data.session : null;
        const headers = { 'Content-Type': 'application/json' };
        if (session?.access_token) headers.Authorization = 'Bearer ' + session.access_token;
        const response = await fetch(apiBase + '/api/ai/chat', { method: 'POST', headers, body: JSON.stringify({ message, history }) });
        const data = await response.json().catch(() => ({}));
        if (!response.ok) throw new Error(data.detail || 'offline');
        answer = data.answer || '';
      } catch (_) {
        answer = localAnswer(message, await docsKnowledge());
      }
      add(answer, 'bot');
      history.push({ role: 'user', text: message }, { role: 'assistant', text: answer });
      if (history.length > 12) history.splice(0, history.length - 12);
    } finally {
      send.disabled = false;
      send.textContent = 'Send';
      input.focus();
    }
  });
})();
