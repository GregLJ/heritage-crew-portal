// A half-written note must never leave the page except through "Add note".
// Runs the script from public/index.html against a small stand-in for the page and the
// server. No network and no database. The group rules are the real ones. Run: npm test
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { parseGroups } from "../functions/_shared/member-validation.ts";

const html = readFileSync(new URL("../public/index.html", import.meta.url), "utf8");
const script = html.match(/<script type="module">([\s\S]*?)<\/script>/)[1].replace(/^import .*$/m, "");

class Element {
  constructor(tag) {
    Object.assign(this, { tag, kids: [], own: "", on: {}, dataset: {}, value: "", checked: false });
    const names = this.names = new Set();
    this.classList = {
      add: (n) => names.add(n), remove: (n) => names.delete(n), contains: (n) => names.has(n),
      toggle: (n, on) => on ? names.add(n) : names.delete(n),
    };
  }
  get textContent() { return this.own + this.kids.map((k) => k.textContent ?? k).join(""); }
  set textContent(text) { this.own = text; this.kids = []; }
  get childElementCount() { return this.kids.length; }
  get selectedOptions() { return []; }
  append(...kids) { this.kids.push(...kids); }
  replaceChildren(...kids) { this.own = ""; this.kids = kids; }
  addEventListener(name, run) { this.on[name] = run; }
}
class Option extends Element {
  constructor(text, value) { super("option"); this.own = text; this.value = value; }
}

const person = (id, last_name) => ({ id, first_name: "Test", last_name, roadname: null, email: null, is_active: true });

async function openPage() {
  const ids = {};
  for (const [, tag, id] of html.matchAll(/<(\w+)[^>]*\bid="([^"]+)"/g)) ids[id] = new Element(tag);
  const members = [person("m1", "One"), person("m2", "Two")];
  const contacts = Object.fromEntries(members.map(({ id }) => [id, {
    groups: { phone: { id: "p", phone_number: "555-0100" }, address: null, emergency: null, vehicle: null },
    notes: [],
  }]));
  const writes = [];

  function write(body) {
    writes.push(body);
    const member = members.find((m) => m.id === body.memberId);
    if (body.action === "add_note") {
      const note = { id: `n${writes.length}`, note_text: body.note, created_at: new Date().toISOString() };
      contacts[member.id].notes.unshift(note);
      return Response.json({ ok: true, note });
    }
    if (body.action === "archive") member.is_active = false;
    if (body.action === "restore") member.is_active = true;
    if (body.groups) {
      const groups = parseGroups(body.groups);
      if (typeof groups === "string") return Response.json({ error: groups }, { status: 400 });
      for (const [name, values] of groups) {
        contacts[member.id].groups[name] = Object.values(values).some((v) => v !== null) ? { id: "x", ...values } : null;
      }
    }
    Object.assign(member, body.fields);
    return Response.json({ ok: true, member: { ...member }, contact: structuredClone(contacts[member.id]) });
  }

  const routes = {
    "/api/config": () => ({}),
    "/api/me": () => ({ tier: "admin", caps: [], memberId: "m1", isAdmin: true, isOfficer: false }),
    "/api/admin/pending": () => ({ pending: [], members: [] }),
    "/api/admin/roster": () => ({ members }),
    "/api/admin/member": (url) => {
      const id = url.searchParams.get("id");
      return {
        member: { ...members.find((m) => m.id === id) }, contact: structuredClone(contacts[id]),
        status: "Full Patch", patch_history: [], officer_history: [], position_types: [],
      };
    },
  };
  const fetch = async (path, options = {}) => {
    const url = new URL(path, "http://test");
    if (url.pathname === "/api/admin/member-write") return write(JSON.parse(options.body));
    return Response.json(routes[url.pathname](url));
  };
  const session = { user: { id: "u", email: "admin@example.test" }, access_token: "t" };
  const createClient = () => ({ auth: {
    getSession: async () => ({ data: { session } }), onAuthStateChange() {}, signOut: async () => {},
  } });
  const document = {
    getElementById: (id) => ids[id] ?? assert.fail(`no element #${id}`),
    createElement: (tag) => new Element(tag), querySelector: () => null,
  };
  const window = { location: { href: "http://test/", origin: "http://test" } };
  const AsyncFunction = (async () => {}).constructor;
  await new AsyncFunction("document", "fetch", "createClient", "window", "history", "confirm", "Option", script)(
    document, fetch, createClient, window, { replaceState() {} }, () => true, Option);

  return {
    $: (id) => ids[id], writes,
    view: (row) => ids["roster-body"].kids[row].kids.at(-1).kids[0].on.click(),
    click: (id) => ids[id].on.click(),
    submit: (id) => ids[id].on.submit({ preventDefault() {} }),
  };
}

test("Save changes leaves the note draft alone; Add note then saves it", async () => {
  const { $, writes, view, click, submit } = await openPage();
  await view(0);
  $("f-note-note_text").value = "Draft note";
  $("f-roadname").value = "Changed";
  await submit("edit");
  assert.equal($("save-msg").textContent, "Saved.");
  assert.deepEqual(writes, [{ action: "update", memberId: "m1", fields: { roadname: "Changed" } }]);
  assert.equal($("f-note-note_text").value, "Draft note");
  assert.doesNotMatch($("detail-summary").textContent, /Draft note/);

  await click("note-add");
  assert.deepEqual(writes[1], { action: "add_note", memberId: "m1", note: "Draft note" });
  assert.equal($("note-msg").textContent, "Note added.");
  assert.equal($("f-note-note_text").value, "");
  assert.match($("notes-list").textContent, /Draft note/);
});

test("no other request carries the note draft, and only changing member clears it", async () => {
  const { $, writes, view, click, submit } = await openPage();
  await view(0);
  $("f-note-note_text").value = "Draft note";
  await submit("edit");
  assert.equal($("save-msg").textContent, "No changes to save.");
  $("f-phone-phone_number").value = ""; // deletes the phone group
  await submit("edit");
  $("f-date_joined").value = "2020-01-01";
  await submit("other");
  await click("detail-archive");
  await click("detail-archive");
  assert.deepEqual(writes, [
    { action: "update", memberId: "m1", groups: { phone: { phone_number: null } } },
    { action: "update", memberId: "m1", fields: { date_joined: "2020-01-01" } },
    { action: "archive", memberId: "m1" },
    { action: "restore", memberId: "m1" },
  ]);
  assert.equal($("f-note-note_text").value, "Draft note");
  await view(1);
  assert.equal($("f-note-note_text").value, "");
  assert.equal(writes.length, 4);
});

test("the Edit card has one Notes heading", () => {
  assert.equal(html.match(/<h5>Notes<\/h5>/g).length, 1);
});
