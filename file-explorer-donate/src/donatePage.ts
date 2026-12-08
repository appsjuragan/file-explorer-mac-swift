export function renderDonatePage(allowDemoCheckout: boolean): string {
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width,initial-scale=1">
  <title>Support File Explorer</title>
  <style>
    :root { color-scheme: light dark; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif; }
    body { margin: 0; padding: 32px 16px; display: flex; justify-content: center; background: #f3f6fb; color: #1a202c; }
    @media (prefers-color-scheme: dark) {
      body { background: #14181f; color: #eef2f7; }
      .card { background: #1e2430 !important; border-color: #2f3848 !important; }
      .pill { background: #262f3f !important; border-color: #3a465c !important; color: #eef2f7 !important; }
      input { background: #161b24 !important; color: #eef2f7 !important; border-color: #3a465c !important; }
      .keybox { background: #14181f !important; border-color: #3a465c !important; }
    }
    .card { width: 100%; max-width: 460px; background: #fff; border: 1px solid #dde3ee; border-radius: 14px; padding: 28px; box-shadow: 0 10px 30px rgba(0,0,0,.07); }
    h1 { font-size: 21px; margin: 0 0 8px; }
    p { font-size: 14px; line-height: 1.5; color: #5a6578; margin: 0 0 18px; }
    .amounts { display: grid; grid-template-columns: repeat(3, 1fr); gap: 8px; margin-bottom: 14px; }
    .pill { padding: 10px; border: 1px solid #cbd5e1; border-radius: 8px; background: #f8fafc; font-weight: 600; cursor: pointer; font-size: 14px; }
    .pill.active { border-color: #0067c0; background: rgba(0,103,192,.12); color: #0067c0; }
    .row { display: flex; gap: 8px; margin-bottom: 16px; }
    input { flex: 1; padding: 10px 12px; border-radius: 8px; border: 1px solid #cbd5e1; font-size: 14px; }
    .btn { width: 100%; padding: 11px 14px; border: 0; border-radius: 8px; background: #0067c0; color: #fff; font-weight: 600; font-size: 14px; cursor: pointer; }
    .btn:disabled { opacity: .6; cursor: default; }
    .keybox { margin-top: 16px; padding: 14px; border-radius: 8px; border: 1px dashed #94a3b8; background: #f8fafc; font-family: ui-monospace, SFMono-Regular, monospace; font-size: 15px; text-align: center; word-break: break-all; }
    .status { font-size: 13px; margin-top: 12px; color: #059669; }
    .err { color: #dc2626; }
    .muted { font-size: 12px; color: #64748b; margin-top: 10px; }
  </style>
</head>
<body>
  <main class="card">
    <h1>Support File Explorer</h1>
    <p>Make a small one-time donation to receive a supporter key. Activating your key removes all donate reminders across File Explorer (valid on up to 3 Macs).</p>

    <div id="checkout-ui">
      <div class="amounts">
        <button type="button" class="pill" data-cents="300">$3</button>
        <button type="button" class="pill active" data-cents="500">$5</button>
        <button type="button" class="pill" data-cents="1000">$10</button>
      </div>
      <div class="row">
        <input id="customDollars" type="number" min="1" max="1000" step="1" value="5" aria-label="Amount in USD">
      </div>
      <button id="donateBtn" class="btn">Donate $5 &amp; Get Key</button>
      ${allowDemoCheckout ? '<p class="muted">Demo checkout mode is active (no real card charged). Set <code>STRIPE_SECRET_KEY</code> for live payments.</p>' : ""}
    </div>

    <div id="result-ui" hidden>
      <p><strong>Thank you for supporting File Explorer!</strong> Copy your key below and paste it into File Explorer:</p>
      <div class="keybox" id="keyOutput"></div>
      <button id="copyBtn" class="btn" style="margin-top:10px;">Copy Key</button>
    </div>

    <div id="status" class="status"></div>
  </main>

  <script>
    let cents = 500;
    const pills = document.querySelectorAll('.pill');
    const custom = document.getElementById('customDollars');
    const donateBtn = document.getElementById('donateBtn');
    const statusEl = document.getElementById('status');

    function setAmount(nextCents) {
      cents = Math.max(100, Math.round(nextCents));
      donateBtn.textContent = 'Donate $' + (cents / 100).toFixed(cents % 100 === 0 ? 0 : 2) + ' & Get Key';
    }

    pills.forEach(p => p.addEventListener('click', () => {
      pills.forEach(x => x.classList.remove('active'));
      p.classList.add('active');
      const v = Number(p.dataset.cents);
      custom.value = String(v / 100);
      setAmount(v);
    }));

    custom.addEventListener('input', () => {
      pills.forEach(x => x.classList.remove('active'));
      const d = Number(custom.value);
      if (Number.isFinite(d) && d >= 1) setAmount(d * 100);
    });

    async function showKey(key) {
      document.getElementById('checkout-ui').hidden = true;
      document.getElementById('result-ui').hidden = false;
      document.getElementById('keyOutput').textContent = key;
      document.getElementById('copyBtn').onclick = async () => {
        await navigator.clipboard.writeText(key);
        statusEl.textContent = 'Key copied to clipboard.';
        statusEl.className = 'status';
      };
    }

    donateBtn.addEventListener('click', async () => {
      donateBtn.disabled = true;
      statusEl.textContent = 'Creating donation session…';
      statusEl.className = 'status';
      try {
        const res = await fetch('/api/v1/donations/checkout', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ amountCents: cents, currency: 'usd' })
        });
        const data = await res.json();
        if (!res.ok) throw new Error(data.error || 'Checkout failed');
        if (data.mode === 'stripe') {
          window.location.href = data.checkoutUrl;
          return;
        }
        const done = await fetch('/api/v1/donations/demo-complete', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ sessionId: data.sessionId })
        });
        const issued = await done.json();
        if (!done.ok) throw new Error(issued.error || 'Completion failed');
        await showKey(issued.key);
        statusEl.textContent = 'Key ready! Paste it into File Explorer.';
      } catch (err) {
        statusEl.textContent = err.message;
        statusEl.className = 'status err';
      } finally {
        donateBtn.disabled = false;
      }
    });

    const params = new URLSearchParams(window.location.search);
    const sid = params.get('session_id');
    if (sid) {
      fetch('/api/v1/donations/claim', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ sessionId: sid })
      })
        .then(r => r.json())
        .then(d => {
          if (d.key) return showKey(d.key);
          statusEl.textContent = 'Payment status: ' + (d.status || 'pending');
        })
        .catch(() => { statusEl.textContent = 'Unable to claim key yet.'; statusEl.className = 'status err'; });
    }
  </script>
</body>
</html>`;
}
