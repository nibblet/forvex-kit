// forVEX app-site frame: the Apps menu. Reference only; port it to the site's own stack.
// Opens on the button, closes on a click outside, Escape, picking a link, or scrolling.
(function () {
  document.querySelectorAll("[data-fx-apps]").forEach(function (root) {
    var button = root.querySelector(".fx-apps-button");
    var panel = root.querySelector(".fx-apps-panel");
    if (!button || !panel) return;

    function set(open) {
      button.setAttribute("aria-expanded", open ? "true" : "false");
      panel.hidden = !open;
    }
    function close() { set(false); }

    button.addEventListener("click", function () {
      set(button.getAttribute("aria-expanded") !== "true");
    });
    panel.addEventListener("click", function (e) {
      if (e.target.closest("a")) close();
    });
    document.addEventListener("pointerdown", function (e) {
      if (!root.contains(e.target)) close();
    });
    document.addEventListener("keydown", function (e) {
      if (e.key === "Escape" && button.getAttribute("aria-expanded") === "true") {
        close();
        button.focus();
      }
    });
    window.addEventListener("scroll", close, { passive: true });
  });
})();
