import { Field, FieldDescription, FieldLabel } from '@/components/ui/field'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { RETIRED_TAIL_POLICY_NOTE, TAIL_POLICY_CHOICES, TAIL_POLICY_LABELS, type TailPolicy } from '@/lib/types'

interface BlockTailPolicyFieldProps {
  value: TailPolicy
  onChange: (value: TailPolicy) => void
  idPrefix: string
}

// What covers the end of a slot where no whole programme fits (issue #108). The
// tail filler is the old behaviour: whole pool items, however many short ones it
// takes, until the tail rule runs out and the channel fallback takes over.
// Leaving it empty is honest, and the guide reports the hole. Cutting the next
// programme is gone (issue #162): two minutes of an episode is not television,
// so a programme airs whole or does not air at all.
export function BlockTailPolicyField({ value, onChange, idPrefix }: BlockTailPolicyFieldProps) {
  // A row stored before the policy was retired still says 'cut'. The select has
  // no such option, so it falls back to the filler it really behaves as, and the
  // note says what happened instead of silently showing a different policy.
  const selected: TailPolicy = value === 'skip' ? 'skip' : 'filler'
  return (
    <Field>
      <FieldLabel htmlFor={`${idPrefix}-tail-policy`}>When nothing fits the end of the slot</FieldLabel>
      <Select value={selected} onValueChange={(v) => onChange(v as TailPolicy)}>
        <SelectTrigger id={`${idPrefix}-tail-policy`} className="w-64" data-testid={`${idPrefix}-tail-policy`}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {TAIL_POLICY_CHOICES.map((p) => (
            <SelectItem key={p} value={p}>
              {TAIL_POLICY_LABELS[p]}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      {value === 'cut' && (
        <p className="text-sm text-amber-500" data-testid={`${idPrefix}-tail-retired`}>
          {RETIRED_TAIL_POLICY_NOTE}
        </p>
      )}
      <FieldDescription>
        {selected === 'filler'
          ? 'The tail filler covers it with whole items of the tail pool. A run of short items can turn the end of the slot into minutes of bumpers, which the channel guide reports.'
          : 'Nothing covers it. Players hold the last frame or idle until the next item, and the channel guide reports the hole.'}
      </FieldDescription>
    </Field>
  )
}
