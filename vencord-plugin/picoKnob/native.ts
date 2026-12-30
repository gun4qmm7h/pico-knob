import { request } from "http";

// Runs in Discord's main process, because Discord blocks web requests to this PC from its window.
export function sendCall(_: unknown, body: string) {
    const req = request({ host: "localhost", port: 8766, path: "/discord", method: "POST", timeout: 1000, headers: { "Content-Type": "application/json", "Content-Length": Buffer.byteLength(body) } }, res => res.resume());
    req.on("error", () => { }); // spotify.ps1 is not running
    req.on("timeout", () => req.destroy());
    req.end(body);
}
