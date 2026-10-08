// Unit tests for the CloudFront Function, run with `node --test tests/function`.
// The template is rendered the same way Terraform's templatefile() renders it,
// then executed in an isolated context with a CloudFront-shaped event.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import vm from "node:vm";

const template = readFileSync(
  new URL("../../src/directory-index.js.tftpl", import.meta.url),
  "utf8",
);

function render({ index = "index.html" } = {}) {
  const vars = { index_json: JSON.stringify(index) };
  const code = template.replace(/\$\{(\w+)\}/g, (match, name) => {
    if (!(name in vars)) throw new Error(`unrendered template variable ${match}`);
    return vars[name];
  });
  const context = vm.createContext({});
  vm.runInContext(code, context);
  return context.handler;
}

function event(uri, querystring = {}) {
  return {
    version: "1.0",
    context: { eventType: "viewer-request" },
    viewer: { ip: "192.0.2.1" },
    request: { method: "GET", uri, querystring, headers: {}, cookies: {} },
  };
}

const handler = render();

test("template has no Terraform variables left unrendered", () => {
  assert.equal(typeof handler, "function");
});

test("root gets the index document", () => {
  assert.equal(handler(event("/")).uri, "/index.html");
});

test("directory path is rewritten in place", () => {
  const res = handler(event("/blog/2026/"));
  assert.equal(res.uri, "/blog/2026/index.html");
  assert.equal(res.statusCode, undefined, "should forward the request, not respond");
});

test("custom index document is used", () => {
  assert.equal(render({ index: "default.htm" })(event("/docs/")).uri, "/docs/default.htm");
});

test("extensionless path redirects to the directory", () => {
  const res = handler(event("/about"));
  assert.equal(res.statusCode, 301);
  assert.equal(res.headers.location.value, "/about/");
});

test("redirect keeps the query string as received", () => {
  const res = handler(event("/search", {
    q: { value: "a%20b" },
    tag: { value: "x", multiValue: [{ value: "x" }, { value: "y" }] },
    flag: { value: "" },
  }));
  assert.equal(res.headers.location.value, "/search/?q=a%20b&tag=x&tag=y&flag");
});

test("files are passed through unchanged", () => {
  for (const uri of ["/style.css", "/img/logo.svg", "/index.html", "/docs/v1.2"]) {
    const res = handler(event(uri));
    assert.equal(res.uri, uri, uri);
    assert.equal(res.statusCode, undefined, uri);
  }
});

test("a dot in a directory name doesn't count as a file", () => {
  const res = handler(event("/v1.2/guide"));
  assert.equal(res.statusCode, 301);
  assert.equal(res.headers.location.value, "/v1.2/guide/");
});
