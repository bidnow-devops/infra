import { test, expect } from "@playwright/test";

test("home page loads over HTTPS without console errors", async ({ page }) => {
  const errors: string[] = [];
  page.on("console", (msg) => {
    if (msg.type() === "error") errors.push(msg.text());
  });

  const response = await page.goto("/");
  expect(response?.status()).toBe(200);
  await expect(page).toHaveTitle(/.+/);
  expect(errors, `console errors: ${errors.join("\n")}`).toHaveLength(0);
});

test("API is reachable from the frontend's origin (/api routing)", async ({ request }) => {
  const res = await request.get("/api/healthz");
  expect(res.status()).toBe(200);
});

test("HTTP redirects to HTTPS", async ({ request, baseURL }) => {
  // No-domain mode serves plain HTTP on the load balancer hostname: there is no HTTPS to redirect to.
  test.skip(baseURL!.startsWith("http://"), "no domain configured: plain HTTP only");
  const httpUrl = baseURL!.replace(/^https:/, "http:");
  const res = await request.get(httpUrl, { maxRedirects: 0 });
  expect([301, 302, 307, 308]).toContain(res.status());
  expect(res.headers()["location"]).toMatch(/^https:/);
});
