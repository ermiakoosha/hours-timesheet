// Runs before the page is drawn, so it never flashes the wrong colours.
try { document.documentElement.dataset.look = localStorage.getItem("hours.look") || "sky"; } catch { document.documentElement.dataset.look = "sky"; }
