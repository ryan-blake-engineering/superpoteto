#!/usr/bin/env node

import { chmodSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { dirname, join, posix, relative } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..");
const PSTACK = ROOT;
const SKILLS = join(PSTACK, "skills");
// Claude Code installs this generated tree; Cursor uses the repository root directly.
const OUT = join(ROOT, "harness");
const TREE = "claude-code";
const ADAPTER = "docs/harness/claude-code.md";
const GUIDE = "docs/guide";
const MANIFESTS = ["plugin.json", ".claude-plugin/plugin.json"];
// Claude Code fills in the variable when it loads an agent. `$$` is a literal `$` in a replacement string.
const SKILL_PATH = "$${CLAUDE_PLUGIN_ROOT}/skills/poteto-mode/SKILL.md";
const COMMAND = "node scripts/generate-harness.mjs";
const GITHUB = "https://github.com/ryan-blake-engineering/superpoteto";
const LINK = /\]\(([^)\s]+)\)/g;
const README = `# SuperPoteto harness tree

This folder is generated from \`skills\`, \`agents\`, \`${GUIDE}\`, \`${ADAPTER}\`, \`README.md\`, \`LICENSE\`, and \`plugin.json\`. Do not edit it by hand.

Cursor uses the repository root directly, and Claude Code installs \`${TREE}/\`. The tree leaves out the rest of the repository, such as \`automations\` and \`assets\`. A relative link to a file that the tree leaves out points at that file on GitHub \`main\` instead.

After editing those sources, run \`${COMMAND}\` from the repository root and commit the result.
`;

const TERMS = [
  { key: "`Task`", re: /`Task`|\bTask (tool|subagent|call)/ },
  { key: "`AskQuestion`", re: /AskQuestion/ },
  { key: "todolist", re: /\btodo ?list\b/i },
  { key: "generalPurpose", re: /generalPurpose/ },
  { key: "poteto-agent", re: /poteto-agent/ },
  { key: "comment-sicko", re: /comment-sicko/ },
  { key: "`readonly: true`", re: /readonly: (true|false)|readonly\/Ask/ },
  { key: "`environment: \"cloud\"`", re: /environment: "(cloud|local)"/ },
  { key: "cloud_base_branch", re: /cloud_base_branch/ },
  { key: "`run_in_background`", re: /run_in_background/ },
  { key: "`resume`", re: /`resume`/ },
  { key: "`file_attachments`", re: /file_attachments/ },
  { key: "claude-", re: /\bclaude-[a-z]+-\d/ },
  { key: "grok-", re: /\bgrok-\d/ },
  { key: "gpt-", re: /\bgpt-\d/ },
  { key: "inherit-parent", re: /inherit-parent/ },
  { key: "pstack-models.mdc", re: /pstack-models\.mdc/ },
  { key: ".cursor/skills/", re: /\.cursor\/skills/ },
  { key: "~/.cursor/plugins/", re: /\.cursor\/plugins|\.cursor-plugin/ },
  { key: ".cursor/rules/", re: /\.cursor\/rules|always-applied rule/ },
  { key: "agent-transcripts", re: /agent-transcripts|\.cursor\/projects/ },
  { key: "Cursor-only features", re: /Bugbot|Cursor [Aa]utomation|cursor\.(sh|com)\/automations|[Cc]loud [Aa]gent|built-in PR tool/ },
];
const ROUTE_KEY = "Run another pstack skill";
const SKILL_NAME = /^[a-z0-9]+(?:-[a-z0-9]+)*$/;

function walk(dir) {
  return readdirSync(dir).flatMap((name) => {
    if (name === ".DS_Store" || name === "node_modules") return [];
    const path = join(dir, name);
    return statSync(path).isDirectory() ? walk(path) : [path];
  });
}

function file(path) {
  return { bytes: readFileSync(path), executable: (statSync(path).mode & 0o111) !== 0 };
}

const skills = readdirSync(SKILLS).filter((name) => existsSync(join(SKILLS, name, "SKILL.md")));

function classify(skill) {
  const dir = join(SKILLS, skill);
  const others = skills.filter((name) => name !== skill).join("|");
  const route = new RegExp(`the \\*\\*(?<bold>${others})\\*\\* skill|\`/(?<command>${others})\``, "g");
  const linksToSkill = (line, name) => line.includes(`(../${name}/`);
  const namesBareSkill = (line) =>
    [...line.matchAll(route)].some(({ groups }) => !linksToSkill(line, groups.bold ?? groups.command));
  const usesCursorNames = new Set();
  for (const path of walk(dir).filter((path) => path.endsWith(".md"))) {
    const text = readFileSync(path, "utf8");
    for (const term of TERMS) if (term.re.test(text)) usesCursorNames.add(term.key);
    if (text.split("\n").some(namesBareSkill)) usesCursorNames.add(ROUTE_KEY);
  }
  const text = readFileSync(join(dir, "SKILL.md"), "utf8");
  const wrap = usesCursorNames.size > 0 && /^# /m.test(text);
  return { usesCursorNames, wrap };
}

const classes = new Map(skills.map((skill) => [skill, classify(skill)]));
const problems = [];
const users = new Map();
for (const [skill, { usesCursorNames, wrap }] of classes) {
  if (usesCursorNames.size > 0 && !wrap) problems.push(`skills/${skill}/SKILL.md uses Cursor names but has no H1`);
  for (const key of usesCursorNames) users.set(key, [...(users.get(key) ?? []), skill]);
  // Cursor runs a skill by its folder name and Claude Code lists it by its frontmatter `name`, so the two must match. The Agent Skills spec limits both to SKILL_NAME.
  const frontmatter = readFileSync(join(SKILLS, skill, "SKILL.md"), "utf8").match(/^---\n([\s\S]*?)\n---/)?.[1] ?? "";
  const name = frontmatter.match(/^name:(.*)$/m)?.[1].trim().replace(/^(["'])(.*)\1$/, "$2");
  if (name !== skill) problems.push(`skills/${skill}/SKILL.md has name ${JSON.stringify(name ?? "")}, not its folder name ${skill}`);
  if (!SKILL_NAME.test(skill) || skill.length > 64) problems.push(`skills/${skill} is not lowercase words joined by hyphens, at most 64 characters`);
}
const adapter = readFileSync(join(PSTACK, ADAPTER), "utf8");
for (const [key, using] of users) {
  if (!adapter.includes(key)) problems.push(`Claude Code adapter has no row for ${key}, used by ${using.join(", ")}`);
}
for (const problem of problems) console.log(`FAIL ${problem}`);
if (problems.length > 0) process.exit(1);

// The pstack-relative path that a relative link in `from` points at, if that path exists.
function resolve(from, href) {
  const target = href.replace(/[#?].*/, "");
  if (!target || /^[a-z][a-z0-9+.-]*:/i.test(target)) return undefined;
  const path = posix.join(posix.dirname(from), target).replace(/\/$/, "");
  return existsSync(join(PSTACK, path)) ? path : undefined;
}

function has(files, path) {
  return files.has(path) || [...files.keys()].some((key) => key.startsWith(`${path}/`));
}

// The adapter rows a skill needs on most runs, inlined so the agent maps Cursor names without reading the whole adapter.
function brief(plugin) {
  return [
    "**In Claude Code.** pstack skills use Cursor names. Map them as you go:",
    "",
    `- \`Task\` → \`Agent\`. \`generalPurpose\` → \`general-purpose\`. \`readonly: true\` → \`Explore\`, and the brief says "do not edit files". \`poteto-agent\` and \`comment-sicko\` → \`${plugin}:poteto-agent\` and \`${plugin}:comment-sicko\`.`,
    "- A `claude-<family>-<version>-<effort>[-fast]` slug → `model: \"<family>\"` and `effort: \"<effort>\"`. Any other slug, `auto`, or `inherit-parent` → omit `model`. Pass both on every `poteto-agent` spawn.",
    "- `run_in_background: false` → pass it, since Claude Code otherwise runs subagents in the background.",
    "- The todolist tool → `TodoWrite`, or a list in your reply. `AskQuestion` → `AskUserQuestion`, or plain text in `-p` mode.",
    "- Another pstack skill → `Read` `../<name>/SKILL.md` from this file and follow it. `~/.cursor/` → `~/.claude/`.",
    "- A step that needs Cursor Automations, Bugbot setup, or a Cursor cloud agent → write `Skipped in Claude Code: <step>.` and go on.",
    "",
    `Read [the full adapter](../../${ADAPTER}) only for a Cursor name not mapped here.`,
  ].join("\n");
}

// Claude Code keeps an install on its cached copy until a manifest's `version` changes. With none, it follows the commit.
function manifest() {
  const { version, ...rest } = JSON.parse(readFileSync(join(PSTACK, "plugin.json"), "utf8"));
  return { bytes: Buffer.from(`${JSON.stringify(rest, null, 2)}\n`), executable: false };
}

// Claude Code can't use a Cursor slug or a Cursor plugin path. An agent with such a slug silently runs on an older model.
function claudeAgent(path, text) {
  const mapped = text
    .replace(/^model: claude-([a-z]+)-[\d-]+-([a-z]+)(?:-fast)?$/m, "model: $1\neffort: $2")
    .replace(/^is_background: .*\n/m, "")
    .replace(/Use the absolute path your parent gave you\. With no path, .*? has the highest `version`\./, `It is at \`${SKILL_PATH}\`.`);
  const left = mapped.match(/^model: claude-.*$|\.cursor\S*/m);
  if (left) throw new Error(`${path} still holds ${left[0]}, which Claude Code can't use. Update claudeAgent in ${COMMAND.split(" ")[1]}.`);
  return mapped;
}

function render() {
  // Skills read the adapter, the guide, and the README at runtime, so Claude Code never fetches them.
  const copies = [
    ...walk(SKILLS),
    ...walk(join(PSTACK, "agents")),
    ...walk(join(PSTACK, GUIDE)),
    join(PSTACK, ADAPTER),
    join(PSTACK, "README.md"),
  ];
  const files = new Map(copies.map((path) => [relative(PSTACK, path), file(path)]));
  const line = brief(JSON.parse(readFileSync(join(PSTACK, "plugin.json"), "utf8")).name);
  for (const [skill, { wrap }] of classes) {
    const path = `skills/${skill}/SKILL.md`;
    const text = files.get(path).bytes.toString("utf8");
    if (wrap) files.get(path).bytes = Buffer.from(text.replace(/^(# .*)\n+/m, `$1\n\n${line}\n\n`));
  }
  files.set("LICENSE", file(join(PSTACK, "LICENSE")));
  for (const path of MANIFESTS) files.set(path, manifest());
  for (const [path, entry] of files) {
    if (path.startsWith("agents/")) entry.bytes = Buffer.from(claudeAgent(path, entry.bytes.toString("utf8")));
  }
  for (const [path, entry] of files) {
    if (!path.endsWith(".md")) continue;
    const text = entry.bytes.toString("utf8").replace(LINK, (link, href) => {
      const target = resolve(path, href);
      if (!target || target.split("/")[0] === ".." || has(files, target)) return link;
      const kind = statSync(join(PSTACK, target)).isDirectory() ? "tree" : "blob";
      return `](${GITHUB}/${kind}/main/${target}${href.slice(href.search(/[#?]|$/))})`;
    });
    entry.bytes = Buffer.from(text);
  }
  return files;
}

// Claude Code installs only the tree, so a relative link that works from the repository root has to work inside the tree too.
// Links to files that the tree leaves out already point at GitHub, so a failure here is a link that leaves the repository.
const files = render();
const rendered = new Map([["README.md", { bytes: Buffer.from(README), executable: false }]]);
const dangling = [];
for (const [path, entry] of files) {
  rendered.set(`${TREE}/${path}`, entry);
  if (!path.endsWith(".md")) continue;
  for (const [, href] of entry.bytes.toString("utf8").matchAll(LINK)) {
    const target = resolve(path, href);
    if (target && !has(files, target)) dangling.push(`harness/${TREE}/${path} links to ${href}, which is not in the tree`);
  }
}
for (const link of dangling) console.log(`FAIL ${link}`);
if (dangling.length > 0) process.exit(1);

if (process.argv.includes("--check")) {
  const onDisk = new Map(existsSync(OUT) ? walk(OUT).map((path) => [relative(OUT, path), file(path)]) : []);
  const drifted = [...new Set([...rendered.keys(), ...onDisk.keys()])].sort().filter((path) => {
    const [want, have] = [rendered.get(path), onDisk.get(path)];
    return !want || !have || !want.bytes.equals(have.bytes) || want.executable !== have.executable;
  });
  for (const path of drifted.slice(0, 20)) console.log(`harness/${path}`);
  if (drifted.length > 0) {
    console.log(`harness is out of date. Run \`${COMMAND}\` and commit the result.`);
    process.exit(1);
  }
  console.log("harness is up to date.");
} else {
  rmSync(OUT, { recursive: true, force: true });
  for (const [path, { bytes, executable }] of rendered) {
    mkdirSync(dirname(join(OUT, path)), { recursive: true });
    writeFileSync(join(OUT, path), bytes);
    chmodSync(join(OUT, path), executable ? 0o755 : 0o644);
  }
  const wrapped = [...classes.values()].filter(({ wrap }) => wrap).length;
  console.log(`${skills.length} skills, ${wrapped} SKILL.md files with the adapter line`);
}
