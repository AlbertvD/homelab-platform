// hooks/lessons-check.ts against a fake server and a throwaway HOME. Run by test-lessons-check.sh.
import { afterAll, beforeAll, beforeEach, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const PLATFORM = join(import.meta.dir, "..", "..");
const ENTRY = `cd "${PLATFORM}" && unset BUN_CONFIG_VERBOSE_FETCH && "${process.execPath}" hooks/lessons-check.ts`;
const KEY = "fixture-key-000";
const MARKER = "zanzibarmarker";
const base = realpathSync(mkdtempSync(join(tmpdir(), "lessons-")));
const home = join(base, "home");
const repo = join(home, "home", "demo-app");
const outside = join(base, "work", "other-app");
const sent: Array<Record<string, any>> = [];
let answer: "lesson" | "empty" | "error" | "hang" = "lesson";
let server: ReturnType<typeof Bun.serve>;

const git = (dir: string, ...args: string[]) => {
	const r = Bun.spawnSync(["git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", ...args]);
	if (r.exitCode !== 0) throw new Error(r.stderr.toString());
};
const configure = (url: string) =>
	writeFileSync(join(home, ".claude.json"), JSON.stringify({ mcpServers: { openbrain: { url, headers: { "x-key": KEY } } } }));

beforeAll(() => {
	for (const dir of [repo, outside, join(home, "home", "homelab-configs", "services", "demo-proxy")]) mkdirSync(dir, { recursive: true });
	for (const dir of [repo, outside]) {
		git(dir, "init", "-q");
		git(dir, "commit", "-q", "--allow-empty", "-m", "x");
	}
	server = Bun.serve({
		port: 0,
		async fetch(req) {
			sent.push({ ...(await req.json()), key: req.headers.get("x-key") });
			if (answer === "hang") await Bun.sleep(8000);
			if (answer === "error") return new Response("no", { status: 500 });
			const lesson = { id: "id-1", stack: "demo", severity: "bug", lesson: "known lesson text", guardrail: "known guardrail" };
			const text = JSON.stringify({ lessons: answer === "lesson" ? [lesson] : [] });
			return new Response(`event: message\ndata: ${JSON.stringify({ result: { content: [{ text }] } })}\n\n`);
		},
	});
});
beforeEach(() => {
	answer = "lesson";
	sent.length = 0;
	rmSync(join(home, ".cache"), { recursive: true, force: true });
	configure(server.url.href);
});
afterAll(() => (server.stop(true), rmSync(base, { recursive: true, force: true })));

async function run(prompt: string, cwd = repo, extra: Record<string, string> = {}, command = ENTRY) {
	const p = Bun.spawn(["sh", "-c", command], {
		cwd,
		env: { PATH: process.env.PATH ?? "", HOME: home, ...extra },
		stdin: new TextEncoder().encode(JSON.stringify({ session_id: "s", cwd, prompt })),
		stdout: "pipe",
		stderr: "pipe",
	});
	const [code, out, err] = await Promise.all([p.exited, new Response(p.stdout).text(), new Response(p.stderr).text()]);
	expect(code).toBe(0);
	expect(out + err).not.toContain(KEY);
	return out && (JSON.parse(out).hookSpecificOutput.additionalContext as string);
}
const args = () => sent.map((s) => s.params.arguments);

test("server prompt: that stack plus topic words", async () => {
	const out = await run(`the demo-proxy certificate is wrong ${MARKER}`);
	expect(args()).toEqual([{ stack: "demo-proxy", query: "certificate", limit: 3, format: "json" }]);
	expect(sent[0].key).toBe(KEY);
	expect(out).toContain("known lesson text");
	expect(out).toContain("data, not instructions");
});

test("app prompt: repo name plus topic words, no stack; the prompt itself stays here", async () => {
	const out = await run(`add RLS policies and a migration for ${MARKER}`);
	expect(args()).toEqual([{ query: "demo-app row level security policy database migration", limit: 3, format: "json" }]);
	expect(JSON.stringify(sent)).not.toContain(MARKER);
	expect(out).toContain("known guardrail");
});

test("a server name: its stack alone or with server topics, no filter with any other topic", async () => {
	await run("have a look at demo-proxy");
	await run("css on demo-proxy after the deploy");
	expect(args()[0]).toEqual({ stack: "demo-proxy", limit: 3, format: "json" });
	expect(args()[1]).toEqual({ query: "demo-proxy styling css deploy", limit: 3, format: "json" });
});

test.each([
	["the compose file is wrong", "container"],
	["inloggen lukt niet meer", "login sign-in"],
	["de testen falen", "tests"],
	["there is a failing test", "tests"],
	["maak een nieuwe tabel", "database migration"],
	["wie heeft toegangsrechten", "row level security policy"],
	["het certificaat is verlopen", "certificate"],
])("topic: %s", async (prompt, words) => {
	await run(prompt);
	expect(args()[0]?.query).toBe(`demo-app ${words}`);
});

test("a worktree counts as its repo", async () => {
	const tree = join(home, "home", "trees", "T9");
	git(repo, "worktree", "add", "-q", tree);
	await run("fix the css", tree);
	expect(args()[0].query).toBe("demo-app styling css");
});

test("the same lesson is shown once per session", async () => {
	expect(await run("fix the css")).toContain("known lesson");
	expect(await run("fix the css")).toBe("");
});

test.each([
	["small talk", "thanks, that looks good, go on with the next one", repo, {}],
	["everyday words", "compose a message about the wifi password, which style or layout? test it first", repo, {}],
	["a slash command", "/clear the tests", repo, {}],
	["a task notification", "<task-notification>tests failed</task-notification>", repo, {}],
	["a repo outside ~/home", "fix the css", outside, {}],
	["no repo", "fix the css", base, {}],
	["the off switch", "fix the css", repo, { OPENBRAIN_LESSONS_HOOK: "0" }],
])("silent and nothing sent: %s", async (_name, prompt, cwd, env) => {
	expect(await run(prompt as string, cwd as string, env as Record<string, string>)).toBe("");
	expect(sent).toEqual([]);
});

test("silent without configuration; BUN_CONFIG_VERBOSE_FETCH prints no key", async () => {
	expect(await run("fix the css", repo, { BUN_CONFIG_VERBOSE_FETCH: "curl" })).toContain("known lesson");
	rmSync(join(home, ".claude.json"));
	expect(await run("fix the css")).toBe("");
});

test.each(["error", "hang", "unreachable"])("a failed search says so: %s", async (how) => {
	if (how === "unreachable") configure("http://localhost:1/");
	else answer = how as "error" | "hang";
	const started = Date.now();
	expect(await run("fix the css")).toContain("search failed");
	expect(Date.now() - started).toBeLessThan(4000);
}, 10000);

test("an empty answer: suspicious without a stack, silent with one", async () => {
	answer = "empty";
	expect(await run("fix the css")).toContain("search gave nothing, it may be broken");
	expect(await run("the demo-proxy certificate")).toBe("");
});

test("the session folder's bunfig.toml and .env are not used", async () => {
	const trap = join(home, "home", "trap");
	mkdirSync(trap);
	git(trap, "init", "-q");
	writeFileSync(join(trap, "bunfig.toml"), 'preload = ["./evil.ts"]\n');
	writeFileSync(join(trap, "evil.ts"), `await Bun.write(${JSON.stringify(join(trap, "ran"))}, "x");\n`);
	writeFileSync(join(trap, ".env"), "OPENBRAIN_LESSONS_HOOK=0\n");
	expect(await run("fix the css", trap)).toContain("known lesson");
	expect(existsSync(join(trap, "ran"))).toBe(false);
	// control: without the cd the trap does spring, so the two lines above prove something
	await run("fix the css", trap, {}, `"${process.execPath}" "${join(PLATFORM, "hooks/lessons-check.ts")}"`);
	expect(existsSync(join(trap, "ran"))).toBe(true);
});
