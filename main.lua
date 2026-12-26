-- Пробки на дорогах по данным Яндекс Карт. Только чтение, без API-ключей.
local API_URL = 'https://export.yandex.ru/bar/reginfo.xml'
local TIMEOUT_MS = 8000
local MAPS_ID = 'yandex-maps'
local DEFAULT_HINTS = {
  [0] = 'Дороги свободны',
  [1] = 'Дороги свободны',
  [2] = 'Дороги почти свободны',
  [3] = 'Местами затруднения',
  [4] = 'Местами затруднения',
  [5] = 'Движение плотное',
  [6] = 'Движение плотное',
  [7] = 'Серьёзные пробки',
  [8] = 'Серьёзные пробки',
  [9] = 'Город стоит',
  [10] = 'Город стоит',
}

local REGIONS = {
  { id = 50, name = 'Пермь', aliases = {} },
  { id = 213, name = 'Москва', aliases = { 'мск' } },
  { id = 2, name = 'Санкт-Петербург', aliases = { 'петербург', 'питер', 'спб' } },
  { id = 54, name = 'Екатеринбург', aliases = { 'екб' } },
  { id = 65, name = 'Новосибирск', aliases = { 'нск' } },
  { id = 47, name = 'Нижний Новгород', aliases = { 'ннов', 'нижний' } },
  { id = 43, name = 'Казань', aliases = {} },
  { id = 56, name = 'Челябинск', aliases = {} },
  { id = 66, name = 'Омск', aliases = {} },
  { id = 51, name = 'Самара', aliases = {} },
  { id = 39, name = 'Ростов-на-Дону', aliases = { 'ростов на дону', 'ростов' } },
  { id = 172, name = 'Уфа', aliases = {} },
  { id = 62, name = 'Красноярск', aliases = {} },
  { id = 193, name = 'Воронеж', aliases = {} },
  { id = 38, name = 'Волгоград', aliases = {} },
  { id = 35, name = 'Краснодар', aliases = {} },
  { id = 194, name = 'Саратов', aliases = {} },
  { id = 55, name = 'Тюмень', aliases = {} },
  { id = 44, name = 'Ижевск', aliases = {} },
  { id = 197, name = 'Барнаул', aliases = {} },
}

local TRAFFIC_COMMANDS = {}
for _, phrase in ipairs({
  'пробки', 'пробки сейчас', 'пробки сегодня', 'пробки в городе', 'пробки на дорогах',
  'какие пробки', 'какие сейчас пробки', 'что с пробками', 'что там с пробками',
  'как там с пробками', 'как с пробками', 'обстановка на дорогах',
  'какая обстановка на дорогах', 'загруженность дорог', 'как дороги', 'что с дорогами',
}) do
  TRAFFIC_COMMANDS[phrase] = true
end

local function trim(value)
  return (tostring(value or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function clip(text, limit)
  text = tostring(text or '')
  local len = utf8.len(text)
  if len and len > limit then
    local cut = utf8.offset(text, limit + 1)
    if cut then return text:sub(1, cut - 1) .. '…' end
  end
  return text
end

local function clean(text)
  text = tostring(text or ''):gsub('\194\160', ' ')
  text = text:gsub('&amp;', '&'):gsub('&quot;', '"'):gsub('&#39;', "'")
  text = text:gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
  return text
end

local function norm_city(value)
  local out = {}
  for _, code in utf8.codes(trim(value)) do
    local ch = nil
    if code >= 0x410 and code <= 0x42F then
      ch = utf8.char(code + 0x20)
    elseif code == 0x401 or code == 0x451 then
      ch = 'е'
    elseif code >= 0x430 and code <= 0x44F then
      ch = utf8.char(code)
    elseif code >= 65 and code <= 90 then
      ch = string.char(code + 32)
    elseif code >= 97 and code <= 122 then
      ch = string.char(code)
    elseif code >= 48 and code <= 57 then
      ch = string.char(code)
    end
    if ch then
      out[#out + 1] = ch
    elseif out[#out] ~= ' ' then
      out[#out + 1] = ' '
    end
  end
  return trim(table.concat(out))
end

local function find_region(city)
  local key = norm_city(city)
  if key == '' then return nil end
  for _, region in ipairs(REGIONS) do
    local all = { region.name }
    for _, alias in ipairs(region.aliases) do all[#all + 1] = alias end
    for _, alias in ipairs(all) do
      local name = norm_city(alias)
      if key == name or key:sub(1, #name + 1) == name .. ' ' then return region end
    end
  end
  return nil
end

local function default_city()
  local cfg = jarvis.settings or {}
  local city = trim(cfg.city)
  if city == '' and type(jarvis.info) == 'table' then city = trim(jarvis.info.city) end
  return city
end

local function resolve_region(city)
  local cfg = jarvis.settings or {}
  if city ~= nil then
    city = trim(city)
    if city ~= '' then
      local numeric = tonumber(city)
      if numeric and numeric == math.floor(numeric) and numeric > 0 then return numeric, nil, nil end
      local region = find_region(city)
      if not region then
        return nil, nil, 'Не знаю, где находится «' .. clip(city, 60) .. '». Укажите код региона в настройках плагина'
      end
      return region.id, region.name, nil
    end
  end
  local numeric = tonumber(trim(cfg.region))
  if numeric and numeric == math.floor(numeric) and numeric > 0 then return numeric, nil, nil end
  local region = find_region(default_city())
  if region then return region.id, region.name, nil end
  return nil, nil, nil
end

local function plural(n, one, few, many)
  local d, h = n % 10, n % 100
  if d == 1 and h ~= 11 then return one end
  if d >= 2 and d <= 4 and (h < 12 or h > 14) then return few end
  return many
end

local function parse_traffic(body)
  local start = body:find('<traffic', 1, true)
  if not start then return nil, 'Яндекс Карты не вернули данные о пробках' end
  local block = body:sub(start)
  local title = clean(block:match('<title>([^<]+)</title>')) or 'городе'
  local level = tonumber(block:match('<level>(%d+)</level>'))
  if not level then return nil, 'Яндекс Карты не вернули балл пробок' end
  local hint = clean(block:match('<hint lang="ru">([^<]+)</hint>') or block:match('<hint>([^<]+)</hint>') or '')
  local time = clean(block:match('<time>([^<]+)</time>') or '')
  return { title = title, level = level, hint = hint, time = time }
end

local function fetch_traffic(region)
  local url = API_URL
  if region then url = url .. '?region=' .. tostring(region) end
  local ok, response = pcall(jarvis.fetch, url, { timeout_ms = TIMEOUT_MS })
  if not ok then return nil, 'нет связи с Яндекс Картами' end
  if type(response) ~= 'table' or not response.ok then
    return nil, 'Яндекс Карты ответили ошибкой' .. (type(response) == 'table' and response.status and (' ' .. tostring(response.status)) or '')
  end
  return parse_traffic(tostring(response.body or ''))
end

local function format_traffic(traffic)
  local level = math.max(0, traffic.level)
  local balls = plural(level, 'балл', 'балла', 'баллов')
  local text = 'Пробки — ' .. traffic.title .. ': ' .. level .. ' ' .. balls .. ' из 10.'
  local hint = traffic.hint
  if hint == '' then hint = DEFAULT_HINTS[level] or '' end
  if hint ~= '' then
    text = text .. ' ' .. hint
    if hint:sub(-1) ~= '.' then text = text .. '.' end
  end
  if traffic.time ~= '' then text = text .. ' Данные Яндекс Карт на ' .. traffic.time .. '.' end
  return text
end

local function traffic_answer(city)
  local region, _, err = resolve_region(city)
  if err then return nil, err end
  local traffic, fetch_err = fetch_traffic(region)
  if not traffic then return nil, fetch_err end
  return format_traffic(traffic)
end

local function maps_active()
  if type(jarvis.plugins) ~= 'table' then return false end
  local list_fn = jarvis.plugins.list
  if list_fn == nil then return false end
  local ok, list = pcall(list_fn)
  if not ok or type(list) ~= 'table' then return false end
  for _, plugin in ipairs(list) do
    if type(plugin) == 'table' and plugin.id == MAPS_ID then return true end
  end
  return false
end

local function refresh_status()
  if maps_active() then
    jarvis.status('Отключён: уже установлен плагин «Яндекс Карты» — пробки показывает он.')
    return true
  end
  local region, name = resolve_region(nil)
  local where = name or (region and ('регион ' .. tostring(region))) or 'город определяется автоматически'
  jarvis.status(clip('Готов: ' .. where, 200))
  return false
end

return {
  init = refresh_status,
  configure = refresh_status,

  command = function(text)
    if refresh_status() then return nil end
    local cfg = jarvis.settings or {}
    if cfg.fast == false then return nil end
    if not TRAFFIC_COMMANDS[trim(text)] then return nil end
    local answer, err = traffic_answer(nil)
    if not answer then return 'Не удалось узнать пробки: ' .. tostring(err) .. '.' end
    return answer
  end,

  panel_action = function(req)
    if type(req) ~= 'table' or trim(req.action) ~= 'check' then return { message = 'Неизвестное действие.' } end
    if refresh_status() then
      return { message = 'Плагин «Пробки» отключён: уже установлен «Яндекс Карты» — пробки и маршруты показывает он.' }
    end
    local answer, err = traffic_answer(nil)
    if not answer then return { message = clip('Не получилось: ' .. tostring(err) .. '.', 500) } end
    return { message = clip(answer, 500) }
  end,

  tools = { {
    name = 'probki_traffic',
    description = 'Текущие пробки на дорогах по данным Яндекс Карт: балл, описание и время. '
      .. 'Вызывай, когда спрашивают про пробки, загруженность дорог или дорожную обстановку. '
      .. 'Если город не назвали — не передавай city. '
      .. 'Если установлен плагин «Яндекс Карты», не вызывай этот инструмент — пробки уже доступны через него.',
    parameters = {
      type = 'object',
      properties = {
        city = { type = 'string', description = 'Город, если пользователь явно назвал другой город' },
      },
    },
    handler = function(args)
      if refresh_status() then
        return 'Плагин «Пробки» отключён: уже установлен «Яндекс Карты» — пробки доступны через него.'
      end
      local city = type(args) == 'table' and type(args.city) == 'string' and trim(args.city) or ''
      if city == '' then city = nil end
      local answer, err = traffic_answer(city)
      if not answer then return 'Не удалось узнать пробки: ' .. tostring(err) .. '.' end
      return answer
    end,
  } },
}
