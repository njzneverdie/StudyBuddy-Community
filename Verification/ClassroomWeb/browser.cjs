const assert = require("node:assert/strict");
const fs = require("node:fs");
const http = require("node:http");
const path = require("node:path");
const { once } = require("node:events");
const { spawn } = require("node:child_process");
const { randomUUID } = require("node:crypto");
const { chromium, webkit, devices } = require("playwright");
const rules = require("../../StudyBuddy/Classroom/classroom.json");
const output = process.env.CLASSROOM_SCREENSHOTS;
const wait = (rules.heartbeatSeconds * 2 + 6) * 1000;

async function host() {
  const child = spawn(process.argv[2], [], { stdio: ["ignore", "pipe", "inherit"] });
  const [line] = await once(child.stdout, "data");
  const [port, code] = String(line).trim().split(" ");
  assert.ok(Number(port) > 0 && code.length === rules.codeLength);
  return { child, port, code };
}

async function submit(page, name, code) {
  await page.getByLabel("房間碼").fill(code);
  await page.getByLabel("課桌上的名字").fill(name);
  await page.getByRole("button", { name: "加入教室" }).click();
}

async function rows(page, expected, awayNames = []) {
  await page.waitForFunction(({ expected, awayNames }) => {
    const rows = [...document.querySelectorAll("#seats li")];
    return rows.length === expected.length && rows.every((row, i) => (
      row.querySelector("span").textContent === expected[i]
      && row.querySelector("small").textContent.includes(awayNames.includes(expected[i]) ? "暫離" : "正在讀書")
    ));
  }, { expected, awayNames }, { timeout: wait, polling: 100 });
}

async function snap(page, filename) {
  if (output) {
    fs.mkdirSync(output, {recursive: true});
    await page.screenshot({path: path.join(output, filename), fullPage: true});
  }
}

async function run() {
  let backend = await host();
  // Keep the browser origin stable while independently stopping or reconnecting its transport.
  let acceptingRequests = true;
  const proxy = http.createServer((request, response) => {
    if (!acceptingRequests) { request.socket.destroy(); return; }
    const upstream = http.request({ hostname: "127.0.0.1", port: backend.port,
      method: request.method, path: request.url, headers: request.headers }, result => {
        response.writeHead(result.statusCode, result.headers);
        result.pipe(response);
      });
    upstream.on("error", () => response.destroy());
    request.pipe(upstream);
  });
  proxy.listen(0, "127.0.0.1");
  await once(proxy, "listening");
  const origin = "http://127.0.0.1:" + proxy.address().port;
  const engine = process.env.CLASSROOM_BROWSER === "chromium" ? chromium : webkit;
  let browser;
  try {
    browser = await engine.launch();
    const contexts = await Promise.all(Array.from({length: 4}, () =>
      browser.newContext({...devices["iPhone 15"], viewport: {width: 393, height: 852}, locale: "zh-TW"})));
    await contexts[0].addInitScript(() => {
      const now = Date.now.bind(Date), timeout = window.setTimeout.bind(window);
      Date.now = () => now() + 8 * 60 * 60 * 1000;
      window.setTimeout = (callback, ms, ...args) => {
        if (callback.name === "clearPin") window.testPINMilliseconds = ms;
        return timeout(callback, ms, ...args);
      };
    });
    const users = await Promise.all(contexts.map(async context => {
      const page = await context.newPage();
      page.setDefaultTimeout(wait);
      const exceptions = [];
      page.on("pageerror", error => exceptions.push(error.message));
      await page.goto(origin);
      return {page, exceptions};
    }));
    const names = ["Mochi", "佳怡", "Leon", "小樹"];
    const [alice, bea, charlie, dee] = users.map(user => user.page);
    const wrong = (backend.code[0] === rules.alphabet[0] ? rules.alphabet[1] : rules.alphabet[0]) + backend.code.slice(1);
    await alice.goto("about:blank");
    await alice.goto(origin + "/#" + backend.code);
    await alice.waitForFunction(code => document.getElementById("code").value === code, backend.code);
    assert.equal(await alice.getByLabel("房間碼").inputValue(), backend.code);
    const link=alice.getByRole("link",{name:"在 StudyBuddy App 開啟"});
    assert.equal(await link.getAttribute("href"),"studybuddy-pocket://classroom?code="+backend.code);
    await alice.getByLabel("房間碼").fill("0".repeat(rules.codeLength));
    assert.equal(await alice.locator("#nativeLink").getAttribute("href"),null);
    assert.equal(await link.count(),0);
    await alice.getByLabel("房間碼").fill((backend.code.slice(0,4)+"-"+backend.code.slice(4)).toLowerCase());
    assert.equal(await link.getAttribute("href"),"studybuddy-pocket://classroom?code="+backend.code);
    assert.equal(new URL(alice.url()).hash, "");
    await alice.getByLabel("房間碼").fill("");
    await alice.goto(origin + "/#" + backend.code);
    await alice.waitForFunction(code => document.getElementById("code").value === code, backend.code);
    assert.equal(new URL(alice.url()).hash, "");
    await submit(alice, names[0], "ab");
    await alice.getByRole("status").filter({hasText: "輸入完整的房間碼"}).waitFor();
    await submit(alice, names[0], wrong);
    await alice.getByRole("status").filter({hasText: "房間碼已失效"}).waitFor();
    await alice.locator("#entry summary").click();
    await alice.getByLabel("毛色").selectOption("cocoa");
    await alice.getByLabel("穿搭",{exact:true}).selectOption("jersey");
    await alice.getByLabel("今日目標（同學可見）").fill("完成機率習題");
    await alice.waitForFunction(()=>document.querySelector("#preview img")?.naturalWidth>0);
    for (const [i, {page}] of users.entries()) {
      await submit(page, names[i], backend.code);
      await rows(page, names.slice(0, i + 1));
    }
    await rows(alice, names);
    assert.equal(await link.count(),0);
    assert.equal(await alice.locator("#nativeLink").getAttribute("href"),null);
    await snap(alice, "four-seats.png");
    await alice.locator("#pair").click();
    await alice.locator("#pairBox").waitFor();
    const pairingCode = await alice.locator("#pin").textContent();
    const life = await alice.evaluate(() => window.testPINMilliseconds);
    assert.ok(life > (rules.pairingSeconds - 5) * 1000 && life <= rules.pairingSeconds * 1000,
      "a phone eight hours ahead should display the full remaining PIN lifetime");
    assert.match(pairingCode, new RegExp("^\\d{" + rules.pairingLength + "}$"));
    const speaker = randomUUID(), screenID = randomUUID();
    async function command(action, fields = {}) {
      const response = await fetch(origin + rules.path, {method:"POST", headers:{"Content-Type":"application/json"},
        body:JSON.stringify({code:backend.code, memberID:screenID, credential:speaker, action, sequence:1, ...fields})});
      return response.json();
    }
    const watched = await command("watch");
    assert.deepEqual(watched.seats[0].profile.look,{fur:"cocoa",outfit:"jersey"});
    assert.equal(watched.seats[0].profile.goal.expiresAt,await alice.evaluate(()=>{
      const d=new Date(); d.setHours(24,0,0,0);return (d-Date.UTC(2001,0,1))/1000;
    }));
    await bea.locator("#seats li").filter({hasText:names[0]}).getByRole("img",{name:"可可色吉娃娃，球衣"}).waitFor();
    await bea.locator("#seats .goal").filter({hasText:"今日目標 · 完成機率習題"}).waitFor();
    assert.equal(await bea.locator("#seats button").count(),0);
    assert.equal((await command("profile",{memberID:watched.seats[0].id,profile:watched.seats[0].profile})).error,"unauthorized");
    for(const user of watched.seats.slice(1))assert.equal(user.profile?.goal??null,null);
    assert.equal(watched.pairingCode, undefined);
    const memberID = watched.seats[0].id;
    assert.ok(!(await command("claimSpeaker", {memberID, pairingCode})).error);
    assert.ok(!(await command("say", {memberID, text:"一起讀書"})).error);
    assert.equal((await command("watch")).seats[0].bubble.text, "一起讀書");
    console.log("Browser-issued private PIN paired a Mac; another watcher saw the seat's bubble.");
    console.log("Four independent mobile browsers share all four seats in join order.");

    const secondTab = await contexts[1].newPage();
    await secondTab.goto(origin);
    await rows(secondTab, names);
    const edit=async page=>page.getByRole("button",{name:"編輯我的穿搭與目標"}).click();
    const save=async page=>page.getByRole("button",{name:"儲存穿搭與目標"}).click();
    await edit(secondTab);await secondTab.locator("#goal").fill("過期頁籤的草稿");
    await edit(bea);await bea.locator("#fur").selectOption("honey");await bea.locator("#outfit").selectOption("scarf");
    await bea.locator("#goal").fill("樹".repeat(rules.maxGoalLength+1));await save(bea);
    await bea.getByRole("status").filter({hasText:"今日目標最多"}).waitFor();
    await bea.locator("#goal").fill("整理講義");await bea.locator("#goalDone").check();await save(bea);
    await secondTab.locator("#seats .goal.done").filter({hasText:"已完成 · 整理講義"}).waitFor();
    await save(secondTab);
    await secondTab.getByRole("status").filter({hasText:"座位或日期已更新"}).waitFor();
    await alice.locator("#seats .goal.done").filter({hasText:"已完成 · 整理講義"}).waitFor();
    await alice.locator("#seats li").filter({hasText:names[1]}).getByRole("img",{name:"蜂蜜色吉娃娃，圍巾"}).waitFor();
    await snap(secondTab,"classmate-goals-and-outfits.png");
    await bea.reload();await rows(bea,names);
    await edit(bea);assert.equal(await bea.locator("#goal").inputValue(),"整理講義");
    assert.equal(await bea.locator("#goalDone").isChecked(),true);
    await bea.locator("#goal").fill("");await save(bea);
    await alice.locator("#seats .goal").filter({hasText:"整理講義"}).waitFor({state:"detached"});
    assert.equal((await command("watch")).seats[1].profile.goal??null,null);
    console.log("Peer outfits and goals verified: preview image, local midnight, private ownership, completion, stale editor, reload, length and clear.");
    await edit(bea);await bea.locator("#goal").fill("恢復連線後讀一章");
    acceptingRequests=false;await save(bea);
    await bea.getByRole("status").filter({hasText:"恢復連線後會自動重試"}).waitFor();
    acceptingRequests=true;await bea.evaluate(()=>dispatchEvent(new Event("online")));
    await alice.locator("#seats .goal").filter({hasText:"恢復連線後讀一章"}).waitFor();
    const owner=await bea.evaluate(()=>JSON.parse(localStorage.getItem("StudyBuddy.classroom.membership.v1")));
    const goal={text:"短時效目標",done:false,expiresAt:Date.now()/1000-Date.UTC(2001,0,1)/1000+5};
    const short=await command("profile",{memberID:owner.id,credential:owner.credential,sequence:owner.sequence+1,
      profile:{look:owner.profile.look,goal}});
    assert.ok(!short.error);
    await alice.evaluate(()=>dispatchEvent(new Event("online")));
    const expiring=alice.locator("#seats .goal").filter({hasText:goal.text});await expiring.waitFor();
    acceptingRequests=false;await expiring.waitFor({state:"detached"});acceptingRequests=true;
    assert.equal((await command("watch")).seats[1].profile.goal??null,null);
    console.log("Queued offline edit reached a peer; the peer hid the expired goal from its screen while disconnected.");
    // A previously accepted command can have a higher sequence than a restored browser tab.
    // Send that genuine command before forwarding this tab's first delayed mutation.
    let advance;
    await contexts[1].route("**" + rules.path, async route => {
      const command = route.request().postDataJSON();
      if (command?.action === "away" && command.sequence < 30) {
        advance ??= fetch(origin + rules.path,{method:"POST",headers:{"Content-Type":"application/json"},
          body:JSON.stringify({...command,action:"back",sequence:command.sequence+32})});
        assert.equal((await advance).status,200);
      }
      await route.continue();
    });
    const staleOnce = bea.waitForResponse(async response => response.url().endsWith(rules.path)
      && (await response.json()).error === "stale");
    await bea.getByRole("button", {name: "暫時離開 · 保留座位"}).click();
    await staleOnce;
    await rows(bea, names, [names[1]]);
    await rows(secondTab, names, [names[1]]);
    await secondTab.getByRole("button", {name:"回到原座位"}).waitFor();
    await bea.reload();
    await rows(bea, names, [names[1]]);
    await rows(alice, names, [names[1]]);
    await snap(bea, "away-after-reload.png");
    await bea.getByRole("button", {name: "回到原座位"}).click();
    await rows(bea, names);
    await bea.getByRole("button", {name: "永久離開教室"}).click();
    await bea.getByRole("button", {name: "留下來"}).click();
    await rows(bea, names);
    console.log("Temporary departure, reload, return and cancel-leave preserve slot 2.");

    acceptingRequests = false;
    await bea.getByRole("button", {name: "永久離開教室"}).click();
    await bea.getByRole("button", {name: "確認永久離開"}).click();
    await bea.getByRole("status").filter({hasText:"離開待送出"}).waitFor();
    acceptingRequests = true;
    const remaining = [names[0], names[2], names[3]];
    await bea.getByRole("status").filter({hasText:"課桌已移除"}).waitFor();
    await rows(alice, remaining);
    await rows(dee, remaining);
    await secondTab.getByRole("button", {name:"加入教室"}).waitFor();
    await secondTab.close();
    console.log("Two Safari tabs share one seat; a stale response preserves its credentials and a confirmed leave reaches both tabs.");
    console.log("Permanent leave queued offline is submitted after transport recovery; desks compact.");

    await bea.setViewportSize({width:320,height:568});
    const longest = "W".repeat(rules.maxNameLength);
    await submit(bea, longest, backend.code);
    await rows(bea, [...remaining, longest]);
    const layout = await bea.evaluate(() => {
      const box = id => {
        const r = document.getElementById(id).getBoundingClientRect();
        return {x:r.x, right:r.right, height:r.height};
      };
      return {width:innerWidth, overflow:document.documentElement.scrollWidth, presence:box("presence"), leave:box("exit")};
    });
    await snap(bea, "smallest-iphone.png");
    assert.ok(layout.overflow <= layout.width, "Horizontal overflow with a valid nickname: " + JSON.stringify(layout));
    for (const button of [layout.presence, layout.leave]) {
      assert.ok(button.x >= 0 && button.right <= layout.width && button.height >= 44);
    }
    console.log("320pt phone keeps long valid names within the view and buttons at least 44pt tall.");

    // Closing a host terminates its classroom. Keep the same web origin and open a genuinely new room.
    const stopped = once(backend.child, "exit");
    backend.child.kill();
    await stopped;
    backend = await host();
    await alice.reload();
    await alice.getByRole("status").filter({hasText:"房間碼已失效"}).waitFor();
    await submit(alice, names[0], backend.code);
    await rows(alice, [names[0]]);
    for (const user of users) assert.deepEqual(user.exceptions, []);
    console.log("A replacement host clears expired membership and accepts the new room code.");
    console.log(engine.name() + " mobile classroom acceptance passed.");
  } finally {
    if (browser) await browser.close();
    proxy.closeAllConnections();
    proxy.close();
    backend.child.kill();
  }
}
run().catch(error => {console.error(error);process.exitCode=1;});
