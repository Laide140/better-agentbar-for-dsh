# Contributing

Thanks for taking a look at AgentBar Touch Bar for DeepSeek Harness.

## Development

Requirements:

- macOS 13+ with Xcode Command Line Tools
- Node.js 22+ (Node 24 is what DSH Desktop bundles)
- A Mac with a physical Touch Bar for real display testing

Run the tests:

```sh
node --test test/*.test.mjs
```

Rebuild the native companion:

```sh
./scripts/build-native.sh
```

The script builds an arm64 app bundle at `native/AgentBar.app`. For an
on-hardware preview, install the plug-in directory through DSH Desktop's
**Plugins** page. A synthetic state directory can be rendered off-screen:

```sh
DSH_AGENTBAR_DIR=/path/to/state-dir \
  native/AgentBar.app/Contents/MacOS/agentbar render --bridge --width 685 --theme midnight --out /tmp/bar.png
```

Please include a short description of the user-visible change, the commands
you ran, and the macOS/hardware combination you tested.

## Secrets and local state

Never commit an API key, `~/.dsh/agentbar-touchbar/` state, logs, or screenshots
containing real private conversations. The plug-in looks for the key in
`~/.dsh/agentbar-touchbar/deepseek-api-key` (0600) or `DEEPSEEK_API_KEY`; the
file is intentionally outside this repository and ignored by `.gitignore`.

Use synthetic conversations in fixtures and preview images.

## License

By contributing, you agree that your contribution is released under the MIT
License in [LICENSE](LICENSE).
