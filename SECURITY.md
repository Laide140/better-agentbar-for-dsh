# Security

AgentBar Touch Bar handles local conversation text and an optional DeepSeek
API key. Please do not include either in a public issue.

To report a vulnerability, use the repository's **Security → Report a
vulnerability** flow (GitHub private security advisory) after the repository
is published. Include the affected version, reproduction steps, and impact;
do not attach a real API key.

The plug-in's native bridge listens only on DSH's loopback WebServer. Browser
requests use a custom same-origin header, native requests require the runtime
Bearer token, and state files are created with 0700/0600 permissions. The only
outbound network request is the optional balance check to
`https://api.deepseek.com/user/balance` (or the signed-in DeepSeek account
wallet service as a fallback).
