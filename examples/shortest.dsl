// Copy this raw DSL text into main.lua or bot.lua; the file extension is irrelevant.
/start "Welcome"
text "You wrote: {text}"
shipping_query "Shipping query received"
callback_query:yes "Accepted" alert
/photo "Cover image" https://example.org/cover.jpg
/location 16.8409 96.1735
/poll "Tea?" [Yes, No]
/send "Choose" [Yes:yes, No:no]
/updates
