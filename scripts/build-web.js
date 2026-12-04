"use strict";

const fs = require("node:fs");
const path = require("node:path");
const esbuild = require("esbuild");

const root = path.resolve(__dirname, "..");
const webOutput = path.join(root, "dist", "web");
const capacitorOutput = path.join(root, "www");
const assets = [
  "index.html",
  "native-auth.js",
  "manifest.webmanifest",
  "service-worker.js",
  "pertineo-logo.png"
];

function readEnvValue(source, name) {
  const line = source.split(/\r?\n/).find(entry =>
    new RegExp(`^\\s*${name}\\s*=`).test(entry)
  );
  if (!line) return "";
  let value = line.slice(line.indexOf("=") + 1).trim();
  if ((value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))) {
    value = value.slice(1, -1);
  } else {
    value = value.replace(/\s+#.*$/, "");
  }
  return value.trim();
}

function publicSupabaseConfig() {
  const envPath = path.join(root, ".env");
  if (!fs.existsSync(envPath)) return null;
  const source = fs.readFileSync(envPath, "utf8");
  const supabaseUrl = readEnvValue(source, "SUPABASE_URL");
  const anonKey = readEnvValue(source, "SUPABASE_ANON_KEY");
  if (!supabaseUrl || !anonKey) {
    throw new Error(".env debe contener SUPABASE_URL y SUPABASE_ANON_KEY para empaquetar las apps.");
  }

  const url = new URL(supabaseUrl);
  if (url.protocol !== "https:" || url.pathname !== "/" || url.search || url.hash ||
      url.username || url.password) {
    throw new Error("Las apps publicadas requieren una SUPABASE_URL pública con HTTPS.");
  }
  const isPublishableKey = anonKey.startsWith("sb_publishable_");
  let isLegacyAnonKey = false;
  try {
    const payload = anonKey.split(".")[1];
    isLegacyAnonKey = JSON.parse(Buffer.from(payload, "base64url").toString("utf8")).role === "anon";
  } catch {
    isLegacyAnonKey = false;
  }
  if (!isPublishableKey && !isLegacyAnonKey) {
    throw new Error("SUPABASE_ANON_KEY debe ser una clave publicable/anon, nunca service_role.");
  }
  return { SUPABASE_URL: url.origin, SUPABASE_ANON_KEY: anonKey };
}

function copyAssets(destination) {
  fs.mkdirSync(destination, { recursive: true });
  for (const asset of assets) {
    fs.copyFileSync(path.join(root, asset), path.join(destination, asset));
  }
}

async function buildWeb() {
  await Promise.all([
    esbuild.build({
      entryPoints: [path.join(__dirname, "firebase-client.js")],
      bundle: true,
      format: "iife",
      target: ["es2020"],
      outfile: path.join(root, "firebase-client.js")
    }),
    esbuild.build({
      entryPoints: [path.join(__dirname, "native-auth.js")],
      bundle: true,
      format: "iife",
      target: ["es2020"],
      outfile: path.join(root, "native-auth.js")
    })
  ]);
  copyAssets(capacitorOutput);
  fs.copyFileSync(path.join(root, "firebase-client.js"), path.join(capacitorOutput, "firebase-client.js"));
  fs.mkdirSync(webOutput, { recursive: true });
  for (const file of [...assets, "server.js", ".env.example", "README.md"]) {
    fs.copyFileSync(path.join(root, file), path.join(webOutput, file));
  }
  fs.copyFileSync(path.join(root, "firebase-client.js"), path.join(webOutput, "firebase-client.js"));
  const publicConfig = publicSupabaseConfig();
  const desktopConfigPath = path.join(root, "electron", "public-config.json");
  const webEnvPath = path.join(webOutput, ".env");
  if (publicConfig) {
    fs.writeFileSync(desktopConfigPath, JSON.stringify(publicConfig, null, 2) + "\n");
    fs.writeFileSync(webEnvPath,
      `SUPABASE_URL=${JSON.stringify(publicConfig.SUPABASE_URL)}\n` +
      `SUPABASE_ANON_KEY=${JSON.stringify(publicConfig.SUPABASE_ANON_KEY)}\n`
    );
  } else {
    for (const file of [desktopConfigPath, webEnvPath]) {
      if (fs.existsSync(file)) fs.unlinkSync(file);
    }
  }
  fs.writeFileSync(path.join(webOutput, "package.json"), JSON.stringify({
    name: "pertineo-web",
    version: "1.0.0",
    private: true,
    engines: { node: ">=20.6" },
    scripts: {
      dev: "node --env-file=.env server.js",
      start: "node --env-file=.env server.js"
    }
  }, null, 2) + "\n");
  console.log(`Versión web preparada en ${path.relative(root, webOutput)}.`);
}

buildWeb().catch(error => {
  console.error("No se pudo empaquetar el SDK de Firebase:", error.message);
  process.exitCode = 1;
});
