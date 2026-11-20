for (const window of workspace.windowList()) {
    if (String(window.caption) === "魔兽世界" || String(window.caption) === "World of Warcraft") {
        window.minimized = false;
        workspace.activeWindow = window;
        break;
    }
}
