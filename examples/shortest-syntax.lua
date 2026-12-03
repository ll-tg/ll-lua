// Native-extension counterpart of lazygram/examples/shortest-syntax.lz.
// This is shortest-syntax source; execute via src/launcher/ll-lua examples/shortest-syntax.lua.
/start "Hello"
/photo "Photo" https://example.com/photo.jpg
/document "Manual" ./assets/manual.pdf
/location 16.8409 96.1735
/help "Help" HTML mute
/pin "Hello" HTML pin
/quiet-pin "Hello" HTML mute pin
/edit "Updated" 12345 7
/poll "Tea?" [Yes, No]
/updates
/reply "Reply to the incoming message"
/forward
/copy
/album [photo:https://example.com/a.jpg, video:BAACAg]
/welcome "Welcome" | photo:https://example.com/a.jpg "A photo"
text "You wrote: {text}"
callback_query "Received"
inline_query []
/webhook https://example.com/hook
/off
/send "Choose" [Yes:yes]
/ban 67890
/count 12345
