const numberPattern = /^#?([1-9][0-9]*)$/
const repositoryPattern = /^([A-Za-z0-9][A-Za-z0-9-]{0,38})\/([A-Za-z0-9_.-]{1,100})#([1-9][0-9]*)$/
const urlPattern = /^https:\/\/github\.com\/([A-Za-z0-9][A-Za-z0-9-]{0,38})\/([A-Za-z0-9_.-]{1,100})\/pull\/([1-9][0-9]*)(?:\/(?:commits|checks|files|changes))?\/?(?:[?#]\S*)?$/i

function parseNumber(raw) {
  const number = Number(raw)
  return Number.isSafeInteger(number) && number > 0 ? number : null
}

function validRepo(owner, name) {
  return name !== '.' && name !== '..' ? `${owner}/${name}` : null
}

export function pullRequest(text) {
  if (typeof text !== 'string' || text.length > 1024) return null
  const value = text.trim()
  if (!value || /\s/.test(value)) return null
  const bare = value.match(numberPattern)
  if (bare) {
    const number = parseNumber(bare[1])
    return number ? { number } : null
  }
  const qualified = value.match(repositoryPattern) || value.match(urlPattern)
  if (!qualified) return null
  const repository = validRepo(qualified[1], qualified[2])
  const number = parseNumber(qualified[3])
  return repository && number ? { number, repository } : null
}
