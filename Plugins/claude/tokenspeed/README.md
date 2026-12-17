# TokenSpeed for Claude Code

Shows how fast Claude is writing, live, in the TokenSpeed menu bar app.

While a reply streams, this plugin counts its characters and tool calls and sends the counts, the model's name, the session id and the working folder's name to TokenSpeed on this Mac (`127.0.0.1`). It never sends text, changes nothing in the reply, and never makes Claude wait: reports are not awaited, and while TokenSpeed is closed they are dropped.

Install and remove it from TokenSpeed's menu. Sessions that were already open pick it up when they are reopened.
