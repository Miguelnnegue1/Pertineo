"use strict";

const fs = require("node:fs");
const path = require("node:path");
const { app, BrowserWindow, dialog, shell } = require("electron");
const { createServer } = require("../server.js");

const OAUTH_SCHEME = "com.pertineo.app";
let mainWindow;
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
          (value.startsWith("'") && value.endsWith("'"))) {
        value = value.slice(1, -1);
      } else {
        value = value.replace(/\s+#.*$/, "");
      }
      process.env[match[1]] = value;
    }
  }

  const publicConfigPath = path.join(__dirname, "public-config.json");
  if (fs.existsSync(publicConfigPath)) {
    const publicConfig = JSON.parse(fs.readFileSync(publicConfigPath, "utf8"));
    for (const name of ["SUPABASE_URL", "SUPABASE_ANON_KEY"]) {
      if (!(name in process.env) && typeof publicConfig[name] === "string") {
        process.env[name] = publicConfig[name];
      }
    }
  }
}

function createWindow(port) {
  const window = new BrowserWindow({
    width: 1200,
    height: 800,
    minWidth: 360,
    minHeight: 560,
    backgroundColor: "#F0F2F5",
    icon: path.resolve(__dirname, "..", "pertineo-icon.ico"),
    autoHideMenuBar: true,
    webPreferences: {
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });
  mainWindow = window;
  window.webContents.on("will-navigate", (event, url) => {
    if (!isOAuthAuthorizeUrl(url)) return;
    event.preventDefault();
    void shell.openExternal(url).catch(error => {
      dialog.showErrorBox("No se pudo abrir Google", error.message);
    });
  });
  window.webContents.once("did-finish-load", () => {
    if (!pendingOAuthCallback) return;
    const callback = pendingOAuthCallback;
    pendingOAuthCallback = null;
    deliverOAuthCallback(callback);
  });
  window.once("closed", () => {
    if (mainWindow === window) mainWindow = null;
  });
  window.webContents.setWindowOpenHandler(({ url }) => {
    if (url.startsWith("https://")) void shell.openExternal(url);
    return { action: "deny" };
  });
  void window.loadURL(`http://127.0.0.1:${port}/`);
}

let server;
if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on("second-instance", (_event, commandLine) => {
    const callback = commandLine.find(argument =>
      argument.toLowerCase().startsWith(`${OAUTH_SCHEME}://auth/callback`)
    );
    if (callback) deliverOAuthCallback(callback);
    if (mainWindow && mainWindow.isMinimized()) mainWindow.restore();
    if (mainWindow) mainWindow.focus();
  });
  app.on("open-url", (event, url) => {
    event.preventDefault();
    deliverOAuthCallback(url);
  });
  app.whenReady().then(async () => {
    app.setName("Pertineo");
    app.setAsDefaultProtocolClient(OAUTH_SCHEME);
    loadEnvironmentFile();
    const port = Number(process.env.DESKTOP_PORT || 3100);
    server = await createServer();
    server.once("error", async error => {
      await dialog.showMessageBox({
        type: "error",
        title: "No se pudo iniciar Pertineo",
        message: `No se pudo abrir el servidor local en el puerto ${port}.`,
        detail: error.message
      });
      app.quit();
    });
    server.listen(port, "127.0.0.1", () => createWindow(port));
  }).catch(async error => {
    await dialog.showMessageBox({
      type: "error",
      title: "No se pudo iniciar Pertineo",
      message: error.message
    });
    app.quit();
  });
}

app.on("before-quit", () => {
  if (server && server.listening) server.close();
});

app.on("window-all-closed", () => app.quit());
