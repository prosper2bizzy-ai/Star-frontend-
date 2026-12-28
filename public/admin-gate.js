/* Administrator PIN + email OTP gate. One active device at a time. */
(function () {
  function deviceId() {
    var id = Store.read("deviceId", "");
    if (!id) {
      id = (crypto.randomUUID ? crypto.randomUUID() : String(Date.now()));
      Store.write("deviceId", id);
    }
    return id;
  }

  function shell(html) {
    var host = document.getElementById("adminGate");
    if (!host) {
      host = document.createElement("section");
      host.id = "adminGate";
      host.className = "surface";
      var main = document.querySelector("main");
      if (main) main.insertBefore(host, main.firstChild);
    }
    host.hidden = false;
    host.innerHTML = html;
    return host;
  }

  window.ensureAdminGate = async function () {
    var status;
    try { status = await apiFetch("/api/admin/security/gate"); }
    catch (_) { return true; }
    if (status && status.unlocked) return true;
    return new Promise(function (resolve) {
      askPin(status || {}, resolve);
    });
  };

  function askPin(status, resolve) {
    var creating = !status.pin_set || status.pin_reset_required;
    var host = shell(
      "<h2 style=\"font-size:20px\">Administrator sign-in</h2>" +
      "<p class=\"muted small mt-1\">" + (creating ? "Create a 5-digit PIN. You will use it on every future login." : "Enter your 5-digit PIN. Starlog will email a 6-digit code next.") + "</p>" +
      "<form id=\"pinForm\" class=\"mt-3\">" +
      "<input class=\"input\" id=\"adminPin\" inputmode=\"numeric\" maxlength=\"5\" pattern=\"[0-9]{5}\" placeholder=\"5-digit PIN\" required>" +
      (creating ? "<input class=\"input mt-2\" id=\"adminPin2\" inputmode=\"numeric\" maxlength=\"5\" placeholder=\"Confirm PIN\" required>" : "") +
      "<button class=\"btn btn-primary mt-2\" type=\"submit\">" + (creating ? "Save PIN" : "Continue") + "</button></form>"
    );
    host.querySelector("#pinForm").onsubmit = async function (e) {
      e.preventDefault();
      var pin = host.querySelector("#adminPin").value.trim();
      if (!/^\d{5}$/.test(pin)) { toast("Enter exactly 5 digits.", "error"); return; }
      try {
        if (creating) {
          if (pin !== host.querySelector("#adminPin2").value.trim()) { toast("PINs do not match.", "error"); return; }
          await apiFetch("/api/admin/security/pin", { method: "POST", body: JSON.stringify({ pin: pin }) });
        }
        await apiFetch("/api/admin/security/pin/verify", { method: "POST", body: JSON.stringify({ pin: pin }) });
        askOtp(resolve);
      } catch (err) { toast(err.message || "PIN was not accepted.", "error"); }
    };
  }

  function askOtp(resolve) {
    var host = shell(
      "<h2 style=\"font-size:20px\">Email code</h2>" +
      "<p class=\"muted small mt-1\">Enter the 6-digit code Starlog sent to your administrator email. This account can stay signed in on one device at a time.</p>" +
      "<form id=\"otpForm\" class=\"mt-3\"><input class=\"input\" id=\"adminOtp\" inputmode=\"numeric\" maxlength=\"6\" placeholder=\"6-digit code\" required>" +
      "<button class=\"btn btn-primary mt-2\" type=\"submit\">Unlock dashboard</button></form>"
    );
    host.querySelector("#otpForm").onsubmit = async function (e) {
      e.preventDefault();
      var code = host.querySelector("#adminOtp").value.trim();
      if (!/^\d{6}$/.test(code)) { toast("Enter the 6-digit code.", "error"); return; }
      try {
        var res = await apiFetch("/api/admin/security/otp/verify", { method: "POST", body: JSON.stringify({ code: code, device_id: deviceId(), device_label: navigator.platform || "Browser" }) });
        if (res && res.session_token) Store.write("adminSession", { token: res.session_token });
        host.remove();
        toast("Administrator dashboard unlocked.", "success");
        resolve(true);
      } catch (err) { toast(err.message || "That code was not accepted.", "error"); }
    };
  }
})();
