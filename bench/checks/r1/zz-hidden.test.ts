import { describe, expect, it } from 'vitest'
import { readFileSync } from 'node:fs'
import { BLOCKS } from './block-library'
import { CATEGORIES } from './category'
import { fits, lengthOf } from './library-facts'

const base: [string, number, string][] = JSON.parse(readFileSync(process.env.BASE_BLOCKS!, 'utf8'))
const unserved = (s: number) =>
  CATEGORIES.filter((c) => ![...BLOCKS.values()].some((b) => b.categories.includes(c) && fits(b, [], s)))

describe('hidden check r1', () => {
  it('Half a minute leaves only voice unserved', () => expect(unserved(30)).toEqual(['voice']))
  it('A minute or two still leaves only voice unserved', () => expect(unserved(120)).toEqual(['voice']))
  it('every base Block still exists, unchanged', () => {
    for (const [id, len, json] of base) {
      const b = BLOCKS.get(id as never)
      expect(b, id).toBeDefined()
      expect(lengthOf(b!), id).toBe(len)
      expect(JSON.stringify(b), id).toBe(json)
    }
  })
  it('voice still has no Block of 30 seconds or less', () =>
    expect([...BLOCKS.values()].some((b) => b.categories.includes('voice') && lengthOf(b) <= 30)).toBe(false))
})
