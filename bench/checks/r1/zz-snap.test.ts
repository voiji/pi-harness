import { it } from 'vitest'
import { writeFileSync } from 'node:fs'
import { BLOCKS } from './block-library'
import { lengthOf } from './library-facts'

it('snapshot', () => {
  const rows = [...BLOCKS.values()].map((b) => [b.id, lengthOf(b), JSON.stringify(b)])
  writeFileSync(process.env.SNAP_OUT!, JSON.stringify(rows))
})
