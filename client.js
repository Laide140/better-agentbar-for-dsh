/**
 * AgentBar for DeepSeek Harness — browser half.
 *
 * Lives invisibly in the composer dock of the visible Session. It reports that
 * Session id and the current composer text to the Host, and executes the
 * Host-queued "send" command through the public input action.
 */
window.__ModuleLoader__.load({
  id: "agentbar-touchbar",
  factory(require) {
    const React = require("react");
    const PREFIX = "/agentbar-touchbar";
    const HEADERS = {
      "content-type": "application/json",
      "x-agentbar-touchbar-client": "1",
    };

    function newId() {
      try {
        if (globalThis.crypto?.randomUUID) return globalThis.crypto.randomUUID();
      } catch {
        /* fall through */
      }
      return "ab-" + Math.random().toString(36).slice(2) + "-" + Date.now().toString(36);
    }

    async function postState(clientId, sessionId, draft, open) {
      try {
        await fetch(PREFIX + "/client-state", {
          method: "POST",
          headers: HEADERS,
          cache: "no-store",
          keepalive: open === false,
          body: JSON.stringify({ clientId, sessionId, draft, open }),
        });
      } catch {
        /* DSH may be shutting down; the next heartbeat retries */
      }
    }

    function BridgeProbe(props) {
      const sessionId = props.sessionId;
      const draft = props.useInput((state) => state.draft);
      const clientIdRef = React.useRef(null);
      const actionsRef = React.useRef(props.inputActions);
      const currentRef = React.useRef({ sessionId, draft });
      const lastCommandRef = React.useRef(null);
      if (clientIdRef.current === null) clientIdRef.current = newId();
      actionsRef.current = props.inputActions;
      currentRef.current = { sessionId, draft };
      const clientId = clientIdRef.current;

      // Report immediately on mount and on every authoritative draft change.
      React.useEffect(() => {
        void postState(clientId, sessionId, draft, true);
      }, [clientId, sessionId, draft]);

      // Keep the Host's "visible Session is alive" window open while idling.
      React.useEffect(() => {
        const timer = setInterval(() => {
          const current = currentRef.current;
          void postState(clientId, current.sessionId, current.draft, true);
        }, 1500);
        return () => clearInterval(timer);
      }, [clientId, sessionId]);

      // Leaving a Session (or unloading the page) clears the last observation.
      React.useEffect(() => () => {
        const current = currentRef.current;
        void postState(clientId, sessionId, current.sessionId === sessionId ? current.draft : "", false);
      }, [clientId, sessionId]);

      // Poll for a send queued by the Touch Bar. The first response arms the
      // cursor so a stale Host command cannot submit on page load.
      React.useEffect(() => {
        let stopped = false;
        lastCommandRef.current = null;
        const poll = async () => {
          if (stopped) return;
          const after = lastCommandRef.current;
          const query = new URLSearchParams({ clientId, sessionId });
          if (after !== null) query.set("after", String(after));
          let data;
          try {
            const response = await fetch(PREFIX + "/client-command?" + query.toString(), {
              headers: HEADERS,
              cache: "no-store",
            });
            if (!response.ok) return;
            data = await response.json();
          } catch {
            return;
          }
          if (stopped || !data?.ok) return;
          if (data.command && (after === null || data.command.revision > after)) {
            if (data.command.kind === "send" && data.command.sessionId === currentRef.current.sessionId) {
              try {
                actionsRef.current?.submit?.();
              } catch {
                /* the composer may have become inert between observe and submit */
              }
            }
          }
          if (typeof data.revision === "number") lastCommandRef.current = data.revision;
        };
        void poll();
        const timer = setInterval(() => void poll(), 250);
        return () => {
          stopped = true;
          clearInterval(timer);
        };
      }, [clientId, sessionId]);

      return null;
    }

    return {
      inject: ["slots"],
      apply(ctx) {
        ctx.slots.inject("conversation.composer.dock", () => ctx.slots.register({
          name: "conversation.composer.dock",
          id: "agentbar-touchbar",
          order: 100,
        }, BridgeProbe));
      },
    };
  },
});
