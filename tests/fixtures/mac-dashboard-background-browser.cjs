// Hosted Chromium checks the real dashboard with the synthetic service fixture.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium } = require("playwright");

async function main() {
  const [baseUrl, beforeUrl, output] = process.argv.slice(2);
  const browser = await chromium.launch({args: ["--use-mock-keychain", "--password-store=basic"]});
  try {
    const page = await browser.newPage({
      viewport: {width: 1100, height: 850}, timezoneId: "UTC",
      locale: "en-US", reducedMotion: "reduce",
    });
    page.setDefaultTimeout(10000);
    let serviceReads = 0;
    page.on("request", request => {
      if (new URL(request.url()).pathname === "/background-services") serviceReads++;
    });
    async function open(url) {
      await page.goto(url);
      await page.getByText(/^Updated .*every 5 s/).waitFor();
    }
    async function openBaseline(url) {
      await open(url);
      const section = page.locator("#background-services");
      if (await section.count()) {
        await section.getByText("Disabled but running", {exact: true}).waitFor();
      }
    }
    await openBaseline(beforeUrl);
    const before = await page.screenshot();
    await openBaseline(baseUrl);
    serviceReads = 0;
    const serviceResponse = page.waitForResponse(baseUrl + "/background-services");
    await open(baseUrl);
    const serviceData = await (await serviceResponse).json();
    const section = page.locator("#background-services");
    await section.getByText("Disabled but running", {exact: true}).waitFor();
    assert.equal(await section.locator(".service-name").first().textContent(), serviceData.services[0].name);
    await section.getByText("Retired and absent", {exact: true}).first().waitFor();
    await section.getByText("Weekly work-session maintenance", {exact: true}).waitFor();
    const after = await page.screenshot();
    await page.waitForResponse(baseUrl + "/data");
    assert.equal(serviceReads, 1, "workload poll should not poll background services");

    await page.setViewportSize({width: 390, height: 664});
    await section.locator("summary").first().focus();
    const summary = section.locator("summary").first();
    await summary.press("Enter");
    assert.equal(await summary.evaluate(node => node.parentElement.open), true);
    assert.equal(await section.evaluate(node => node.scrollWidth <= node.clientWidth), true);
    const axe = require.resolve("axe-core/axe.min.js");
    await page.addScriptTag({path: axe});
    const violations = await page.evaluate(async () => (await axe.run("#background-services"))
      .violations.filter(v => ["serious", "critical"].includes(v.impact)).map(v => v.id));
    assert.deepEqual(violations, []);

    await page.setViewportSize({width: 2240, height: 910});
    const comparison = [before, after].map((image, index) =>
      `<figure><figcaption>${index ? "After — Background services" : "Before — Mac workload"}</figcaption>
      <img alt="" src="data:image/png;base64,${image.toString("base64")}"></figure>`).join("");
    await page.setContent(`<style>body{margin:0;display:flex;font:16px system-ui;background:#eee}
      figure{margin:10px}figcaption{padding:8px 0}</style>${comparison}`);
    fs.mkdirSync(output, {recursive: true});
    await page.screenshot({path: path.join(output, "background-services-before-after.png")});
    console.log("Background services browser: visible exceptions, keyboard expansion, no extra poll, compact readout");
  } finally {
    await browser.close();
  }
}

main().catch(error => { console.error(error); process.exitCode = 1; });
