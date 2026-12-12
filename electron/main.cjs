"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { app, BrowserWindow, dialog, shell, Tray, Menu, nativeImage, session } = require("electron");
const { createServer } = require("../server.js");

const APP_ID = "com.pertineo.app";
const OAUTH_SCHEME = "com.pertineo.app";
let mainWindow;
let tray;
let server;
let isQuitting = false;
const startHidden = process.argv.includes("--hidden");
let pendingOAuthCallback = process.argv.find(argument =>
  argument.toLowerCase().startsWith(`${OAUTH_SCHEME}://auth/callback`)
) || null;

function deliverOAuthCallback(url) {
  if (!url || !url.toLowerCase().startsWith(`${OAUTH_SCHEME}://auth/callback`)) return;
  if (!mainWindow || mainWindow.isDestroyed() || mainWindow.webContents.isLoading()) {
    pendingOAuthCallback = url;
    return;
  }
  const callback = JSON.stringify(url);
  void mainWindow.webContents.executeJavaScript(
    `window.dispatchEvent(new CustomEvent("pertineo:oauth-callback",{detail:${callback}}));`
  ).catch(error => console.error("No se pudo entregar el retorno OAuth a Pertineo:", error));
}

function isOAuthAuthorizeUrl(value) {
  try {
    const url = new URL(value);
    return url.pathname === "/auth/v1/authorize" &&
      (url.protocol === "https:" ||
        (url.protocol === "http:" && ["localhost", "127.0.0.1", "::1"].includes(url.hostname)));
  } catch {
    return false;
  }
}

function loadEnvironmentFile() {
  const candidates = [
    path.join(app.getPath("userData"), ".env"),
    path.resolve(__dirname, "..", ".env")
  ];
  for (const file of candidates) {
    if (!fs.existsSync(file)) continue;
    for (const line of fs.readFileSync(file, "utf8").split(/\r?\n/)) {
      const match = line.match(/^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$/);
      if (!match || match[1] in process.env) continue;
      let value = match[2];
      if ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'"))) value = value.slice(1, -1);
      else value = value.replace(/\s+#.*$/, "");
      process.env[match[1]] = value;
    }
  }
  const configPath = path.join(__dirname, "public-config.json");
  if (fs.existsSync(configPath)) {
    const config = JSON.parse(fs.readFileSync(configPath, "utf8"));
    for (const name of ["SUPABASE_URL", "SUPABASE_ANON_KEY"]) {
      if (!(name in process.env) && typeof config[name] === "string") process.env[name] = config[name];
    }
  }
}

function showMainWindow() {
  if (!mainWindow || mainWindow.isDestroyed()) return;
  if (mainWindow.isMinimized()) mainWindow.restore();
  mainWindow.show();
  mainWindow.focus();
}

function rebuildTrayMenu() {
  if (!tray) return;
  tray.setContextMenu(Menu.buildFromTemplate([
    { label: "Abrir PERTINEO", click: showMainWindow },
    { label: "Ocultar ventana", click: () => mainWindow && mainWindow.hide() },
    { type: "separator" },
    {
      label: "Iniciar con Windows",
      type: "checkbox",
      checked: app.getLoginItemSettings().openAtLogin,
      click: item => {
        app.setLoginItemSettings({ openAtLogin: item.checked, openAsHidden: true, args: ["--hidden"] });
        rebuildTrayMenu();
      }
    },
    { type: "separator" },
    { label: "Salir de PERTINEO", click: () => { isQuitting = true; app.quit(); } }
  ]));
}

function createTray() {
  const iconPath = path.resolve(__dirname, "..", "pertineo-icon.ico");
  const fallbackPath = path.resolve(__dirname, "..", "pertineo-logo.png");
  let icon = nativeImage.createFromPath(fs.existsSync(iconPath) ? iconPath : fallbackPath);
  if (icon.isEmpty()) {
    console.warn("No se pudo cargar el icono de PERTINEO para la bandeja del sistema.");
    return;
  }
  if (process.platform === "win32") icon = icon.resize({ width: 16, height: 16 });
  tray = new Tray(icon);
  tray.setToolTip("PERTINEO");
  tray.on("click", showMainWindow);
  tray.on("double-click", showMainWindow);
  rebuildTrayMenu();
}

function createWindow(port) {
  const window = new BrowserWindow({
    width: 1200,
    height: 800,
    minWidth: 360,
    minHeight: 560,
    show: !startHidden,
    backgroundColor: "#F0F2F5",
    icon: path.resolve(__dirname, "..", "pertineo-icon.ico"),
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, "preload.cjs"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });
  mainWindow = window;
  window.on("close", event => {
    if (isQuitting) return;
    event.preventDefault();
    window.hide();
  });
  window.webContents.on("will-navigate", (event, url) => {
    if (!isOAuthAuthorizeUrl(url)) return;
    event.preventDefault();
    void shell.openExternal(url).catch(error => dialog.showErrorBox("No se pudo abrir Google", error.message));
  });
  window.webContents.once("did-finish-load", () => {
    if (!pendingOAuthCallback) return;
    const callback = pendingOAuthCallback;
    pendingOAuthCallback = null;
    deliverOAuthCallback(callback);
  });
  window.once("closed", () => { if (mainWindow === window) mainWindow = null; });
  window.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith("https://")) void shell.openExternal(url);
    return { action: "deny" };
  });
  void window.loadURL(`http://127.0.0.1:${port}/`);
  if (startHidden) window.once("ready-to-show", () => window.hide());
}

function registerProtocol() {
  if (process.defaultApp && process.argv.length >= 2) {
    app.setAsDefaultProtocolClient(OAUTH_SCHEME, process.execPath, [path.resolve(process.argv[1])]);
  } else app.setAsDefaultProtocolClient(OAUTH_SCHEME);
}

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", (_event, commandLine) => {
    const callback = commandLine.find(argument =>
      argument.toLowerCase().startsWith(`${OAUTH_SCHEME}://auth/callback`)
    );
    if (callback) deliverOAuthCallback(callback);
    showMainWindow();
  });
  app.on("open-url", (event, url) => {
    event.preventDefault();
    deliverOAuthCallback(url);
    showMainWindow();
  });

  app.whenReady().then(async () => {
    app.setName("PERTINEO");
    app.setAppUserModelId(APP_ID);
    registerProtocol();
    loadEnvironmentFile();
    session.defaultSession.setPermissionRequestHandler((webContents, permission, callback) => {
      let origin = "";
      try { origin = new URL(webContents.getURL()).origin; } catch {}
      const allowedOrigin = origin === "http://127.0.0.1:3100" || origin === "http://localhost:3100";
      callback(allowedOrigin && permission === "media");
    });
    session.defaultSession.setPermissionCheckHandler((webContents, permission, requestingOrigin) => {
      const allowedOrigin = requestingOrigin === "http://127.0.0.1:3100" || requestingOrigin === "http://localhost:3100";
      return allowedOrigin && permission === "media";
    });
    createTray();
    const port = Number(process.env.DESKTOP_PORT || 3100);
    server = await createServer();
    server.once("error", async error => {
      await dialog.showMessageBox({
        type: "error",
        title: "No se pudo iniciar PERTINEO",
        message: `No se pudo abrir el servidor local en el puerto ${port}.`,
        detail: error.message
      });
      isQuitting = true;
      app.quit();
    });
    server.listen(port, "127.0.0.1", () => createWindow(port));
  }).catch(async error => {
    await dialog.showMessageBox({ type: "error", title: "No se pudo iniciar PERTINEO", message: error.message });
    isQuitting = true;
    app.quit();
  });
  app.on("activate", showMainWindow);
}

app.on("before-quit", () => {
  isQuitting = true;
  if (tray) { tray.destroy(); tray = null; }
  if (server && server.listening) server.close();
});
app.on("window-all-closed", () => {});

app.on("session-end", () => { isQuitting = true; });
