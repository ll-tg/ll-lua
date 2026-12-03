-- Lua policy hooks are independent of the bot's registered routes.
function transform(update)
  return update
end

function route(update)
  return { allow = true, priority = 0 }
end

function authorize(input)
  return input.capability == "telegram.receive"
end

function rate(input)
  return { allow = true, bucket = "telegram", cost = 1 }
end

function before_update(update)
  return { allow = true }
end

function feature_enabled(input)
  return input.feature ~= nil
end
