import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";

/**
 * Ask before every tool call, without a timeout or abort signal, as approval
 * extensions do. The question is long and multiline. The call is always
 * blocked, so nothing runs whatever the answer is.
 */
export default function (pi: ExtensionAPI) {
  pi.registerTool({
    name: "pichat_guarded",
    label: "Guarded fixture",
    description: "Does nothing",
    parameters: Type.Object({}),
    async execute() {
      return { content: [{ type: "text", text: "ran" }], details: {} };
    },
  });

  pi.registerCommand("pichat-guard-short", {
    description: "Ask a question that fits the minibuffer",
    handler: async (_args, ctx) => {
      const value = await ctx.ui.confirm("Short", "Continue?");
      ctx.ui.notify(`short:${value ? "yes" : "no"}`, "info");
    },
  });

  pi.on("tool_call", async (_event, ctx) => {
    const command = Array.from({ length: 60 }, (_, i) => `    echo fixture line ${i + 1}`).join("\n");
    const value = await ctx.ui.select(`Fixture approval: harmless\n\n${command}`, [
      "Allow once",
      "Allow for session",
      "Deny",
      "Decline and stop",
    ]);
    ctx.ui.notify(`guard:${value ?? "<cancelled>"}`, "info");
    return { block: true, reason: `fixture answered ${value ?? "<cancelled>"}` };
  });
}
