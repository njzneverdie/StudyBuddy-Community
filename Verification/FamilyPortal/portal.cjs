// Run with Playwright installed: NODE_PATH="$(npm root -g)" node Verification/FamilyPortal/portal.cjs
const { chromium, webkit, devices } = require("playwright");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const { createHash } = require("node:crypto");

const html = fs.readFileSync(path.join(__dirname, "../../FamilyShare/portal.html"), "utf8");
function hashElement(tag) {
  const source = html.match(new RegExp("<" + tag + ">([\\s\\S]*?)</" + tag + ">"))[1];
  return "'sha256-" + createHash("sha256").update(source).digest("base64") + "'";
}
const csp = "default-src 'none'; script-src " + hashElement("script") + "; style-src " +
            hashElement("style") + "; connect-src 'self'; base-uri 'none'; form-action 'none'";
const token = "a".repeat(43);
const later = Math.floor(Date.now() / 1000) + 3600;
const contents = Buffer.from("synthetic fixture");
const fixture = name => ({name, mimeType:"image/jpeg", buffer:contents});

async function run(engine, options) {
  const browser = await engine.launch();
  const requests = [];
  const uploads = [];
  const proofs = [];
  let expire = false;
  const server = http.createServer(async (request, response) => {
    const url = new URL(request.url, "http://localhost/");
    requests.push(url);
    const json = (status, data) => {
      response.writeHead(status, {"Content-Type":"application/json"});
      response.end(JSON.stringify(data));
    };
    if (url.pathname === "/") {
      response.writeHead(200, {"Content-Type":"text/html; charset=utf-8","Content-Security-Policy":csp});
      response.end(html);
      return;
    }
    if (url.pathname === "/favicon.ico") { response.writeHead(204); response.end(); return; }
    proofs.push(request.headers.authorization);
    if (url.pathname === "/v1/invitation") {
      return json(200,{recipient:"家人的 Mac",expiresAt:expire ? 1 : later,remainingBytes:65536,maxPhotoBytes:8192});
    }
    assert.equal(url.pathname, "/v1/photos");
    assert.equal(request.method, "POST");
    const name = decodeURIComponent(request.headers["x-photo-name"]);
    const id = request.headers["x-photo-id"];
    assert.match(id, /^[a-f0-9-]{36}$/);
    assert.equal(request.headers["content-type"], "image/jpeg");
    const parts = [];
    for await (const part of request) parts.push(part);
    assert.deepEqual(Buffer.concat(parts), contents);
    uploads.push({name, id});
    if (uploads.length === 1) return json(503, {error:"offline"});
    return json(201, {id, duplicate:false});
  });
  await new Promise(resolve => server.listen(0, "127.0.0.1", resolve));
  const endpoint = "http://127.0.0.1:" + server.address().port + "/";
  try {
    const page = await browser.newPage(options);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    page.on("request", request => { assert.equal(new URL(request.url()).origin + "/", endpoint); });
    await page.goto(endpoint + "#" + token);
    await page.getByText("收件人：家人的 Mac", {exact:true}).waitFor();
    assert.equal(page.url(), endpoint);
    assert.equal(await page.getByRole("button", {name:"傳送照片"}).isEnabled(), false);
    const picker = page.locator("#pick");
    const name = "合照 #1.jpg";
    await picker.setInputFiles([fixture(name), fixture("拿掉.jpg"), fixture("家人.jpg")]);
    const removed = page.locator("li").filter({hasText:"拿掉.jpg"});
    await removed.getByRole("button", {name:"移除"}).click();
    assert.equal(uploads.length, 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), true);
    await page.getByRole("button", {name:"將 2 張照片傳給 家人的 Mac"}).click();
    await page.getByText("請查看每張照片旁的傳送結果。").waitFor();
    assert.equal(uploads.length, 2);
    await page.getByRole("button", {name:"重試"}).click();
    await page.getByText("已選 2 張 · 已送達 2 張").waitFor();
    assert.deepEqual(uploads.map(upload => upload.name), [name,"家人.jpg",name]);
    assert.equal(uploads[0].id, uploads[2].id);
    assert.notEqual(uploads[0].id, uploads[1].id);
    assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0);
    await page.reload();
    await page.getByText("請從收件人傳給你的完整邀請連結開啟。").waitFor();
    assert.equal(await picker.isVisible(), false);
    expire = true;
    await page.goto(endpoint + "?" + "v=2#" + token);
    await page.getByText("邀請已失效。請收件人提供新連結。").waitFor();
    assert.equal(await picker.isVisible(), false);
    assert.ok(proofs.every(auth => auth === "Bearer " + token));
    assert.ok(requests.every(url => !url.href.includes(token)));
    assert.deepEqual(errors, []);
  } finally {
    await browser.close();
    await new Promise(resolve => server.close(resolve));
  }
}

(async () => {
  await run(webkit, devices["iPhone 13"]);
  await run(chromium, {viewport:{width:320,height:640}});
  console.log("WebKit and Chromium passed the mobile invitation, consent, retry and expired-link checks.");
})().catch(error => { console.error(error); process.exitCode = 1; });
