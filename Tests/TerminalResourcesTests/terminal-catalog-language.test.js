const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const test = require("node:test");
const vm = require("node:vm");

// Exercise the shipped host's input and language callbacks without a shell or network.
function host() {
    const input = [];
    const elements = new Map();
    const element = () => ({
        children: [], hidden: true, value: "", classList: { toggle() {} },
        dataset: {}, style: {}, listeners: {},
        addEventListener(type, fn) { this.listeners[type] = fn; }, scrollIntoView() {}, querySelector() { return null; },
        querySelectorAll(selector) {
            return this.children.flatMap(el =>
                "." + el.className === selector ? [el] : el.querySelectorAll?.(selector) || []
            );
        },
        setAttribute(key, value) { this[key] = value; },
        append(...children) { this.children.push(...children); },
        replaceChildren() { this.children = []; }
    });
    const document = {
        documentElement: {}, createElement: element, createTextNode: textContent => ({ textContent }),
        getElementById(id) {
            if (!elements.has(id)) elements.set(id, element());
            return elements.get(id);
        },
        querySelectorAll() { return []; }, addEventListener() {}
    };
    const window = {
        addEventListener() {}, clearTimeout() {}, setTimeout() {}, requestAnimationFrame() {},
        webkit: { messageHandlers: { terminalInput: { postMessage: data => input.push(data) } } }
    };
    let onKey, onInput;
    const context = vm.createContext({
        window, document, TextDecoder, innerWidth: 800, innerHeight: 600, FitAddon: { FitAddon: class {} },
        ResizeObserver: class { observe() {} },
        Terminal: class {
            buffer = { active: { type: "normal" } };
            loadAddon() {} open() {} focus() {} hasSelection() { return false; }
            onResize() {} onWriteParsed() {} onScroll() {} onSelectionChange() {}
            attachCustomKeyEventHandler(handler) { onKey = handler; }
            onData(handler) { onInput = handler; }
        }
    });
    for (const file of ["terminal-command-catalog.js", "terminal-host.js"]) {
        const source = fs.readFileSync(path.join(__dirname, "../../Sources/SelectiveRemote/TerminalResources", file), "utf8");
        vm.runInContext(source, context, { filename: file });
    }
    const list = document.getElementById("terminal-suggestions");
    return {
        window, list, input, type: onInput,
        snippetAction(action) {
            const select = document.getElementById("snippets-list").querySelectorAll(".snippet-select")[0];
            select.listeners.contextmenu({ preventDefault() {}, clientX: 10, clientY: 10 });
            document.getElementById("snippet-context-menu").listeners.click({
                target: { closest: () => ({ dataset: { action } }) }
            });
            return document.getElementById("snippet-feedback").textContent;
        },
        key(key) { return onKey({ key, type: "keydown" }); },
        descriptions() { return list.children.map(row => row.children[1].children[1].textContent); }
    };
}

test("open suggestions switch language without changing the selected command or writing to the shell", () => {
    const terminal = host();
    terminal.type("status");
    const original = terminal.descriptions();
    assert.ok(original.includes("SSH и безопасность · Показать состояние SSH-службы Debian/Ubuntu"));
    assert.ok(original.includes("Службы · Показать состояние службы"));
    terminal.key("ArrowDown");
    terminal.key("ArrowDown");
    terminal.window.selectiveTerminalSetLanguage("en-US");
    const english = terminal.descriptions();
    assert.ok(english.includes("SSH and security · Show the SSH service status on Debian or Ubuntu"));
    assert.ok(english.includes("Services · Show the service status"));
    assert.doesNotMatch(english.join(" "), /[а-яё]/i);
    assert.equal(terminal.list.children[1]["aria-selected"], "true");
    terminal.window.selectiveTerminalSetLanguage("ru");
    assert.deepEqual(terminal.descriptions(), original);
    assert.deepEqual(terminal.input, ["status"]);
    assert.equal(terminal.key("Tab"), false);
    assert.equal(terminal.input[1], "\x15sudo systemctl status ");
});

test("dismissed suggestions stay closed across a language change and release the next Escape", () => {
    const terminal = host();
    terminal.type("status");
    assert.equal(terminal.key("Escape"), false);
    assert.equal(terminal.list.hidden, true);
    terminal.window.selectiveTerminalSetLanguage("en");
    assert.equal(terminal.list.hidden, true);
    assert.deepEqual(terminal.input, ["status"]);
    assert.equal(terminal.key("Escape"), true);
});

test("changing the catalog language leaves personal snippet titles, groups and commands untouched", () => {
    const terminal = host();
    terminal.window.selectiveTerminalSetHistory({
        templates: [{ id: "fixture", category: "Службы", title: "Мой статус", command: "echo status " }]
    });
    terminal.type("status");
    terminal.key("ArrowDown");
    terminal.window.selectiveTerminalSetLanguage("en");
    assert.equal(terminal.descriptions()[0], "Службы · Мой статус");
    assert.ok(terminal.descriptions().includes("Services · Show the service status"));
    assert.equal(terminal.key("Tab"), false);
    assert.deepEqual(terminal.input, ["status", "\x15echo status "]);
});

test("completion never submits a script or a newline introduced by template expansion", () => {
    for (const [language, command, warning] of [
        ["ru", "fixtureStatus\nstatus", /строк/],
        ["en", "fixtureStatus ${VALUE}", /line/i]
    ]) {
        const terminal = host();
        terminal.window.selectiveTerminalSetLanguage(language);
        terminal.window.selectiveTerminalSetHistory({
            templates: [{ id: "fixture", category: "Test", title: "Status", command }],
            variables: { VALUE: "first\rsecond" }
        });
        terminal.type("fixtureSt");
        terminal.key("ArrowDown");
        assert.equal(terminal.key("Tab"), false);
        assert.deepEqual(terminal.input, ["fixtureSt"]);
        assert.match(terminal.descriptions()[0], warning);
    }
});

test("the snippet menu blocks multiline insertion but preserves an explicit Run Here", () => {
    const terminal = host();
    terminal.window.selectiveTerminalSetLanguage("en");
    terminal.window.selectiveTerminalSetHistory({
        snippetGroups: [{ id: "test", name: "Test" }],
        templates: [{ id: "fixture", groupID: "test", title: "Status", command: "status\nstatus" }]
    });
    terminal.window.selectiveTerminalSetPanelMode("snippets");
    assert.match(terminal.snippetAction("insert"), /multiple lines/);
    assert.deepEqual(terminal.input, []);
    terminal.snippetAction("runHere");
    assert.deepEqual(terminal.input, ["\x15status\nstatus", "\r"]);
});
