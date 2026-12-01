import { Field, FieldDescription, FieldLabel } from '@/components/ui/field'
import { Input } from '@/components/ui/input'
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from '@/components/ui/select'
import { DEFAULT_TAIL_CUT_MINUTES, TAIL_POLICY_LABELS, type TailPolicy } from '@/lib/types'

interface BlockTailPolicyFieldProps {
  value: TailPolicy
  onChange: (value: TailPolicy) => void
  /** How much of a cut programme the policy may cut off, in minutes. */
  cutMinutes: number
  onCutMinutesChange: (value: number) => void
  idPrefix: string
}

// What covers the end of a slot where no whole programme fits (issue #108). The
// tail filler is the old behaviour: whole pool items, however many short ones it
// takes. Cutting the next programme is what a channel does when the last episode
// of the night runs three minutes past the boundary. Leaving it empty is honest,
// and the guide reports the hole.
export function BlockTailPolicyField({
  value,
  onChange,
  cutMinutes,
  onCutMinutesChange,
  idPrefix,
}: BlockTailPolicyFieldProps) {
  return (
    <Field>
      <FieldLabel htmlFor={`${idPrefix}-tail-policy`}>When nothing fits the end of the slot</FieldLabel>
      <Select value={value} onValueChange={(v) => onChange(v as TailPolicy)}>
        <SelectTrigger id={`${idPrefix}-tail-policy`} className="w-64" data-testid={`${idPrefix}-tail-policy`}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {(Object.keys(TAIL_POLICY_LABELS) as TailPolicy[]).map((p) => (
            <SelectItem key={p} value={p}>
              {TAIL_POLICY_LABELS[p]}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      {value === 'cut' && (
        <div className="flex items-center gap-2">
          <Input
            id={`${idPrefix}-tail-cut`}
            type="number"
            min={1}
            max={360}
            className="w-24"
            value={cutMinutes}
            data-testid={`${idPrefix}-tail-cut`}
            onChange={(e) => onCutMinutesChange(Number(e.target.value) || DEFAULT_TAIL_CUT_MINUTES)}
          />
          <span className="text-sm text-muted-foreground">minutes at most</span>
        </div>
      )}
      <FieldDescription>
        {value === 'filler'
          ? 'The tail filler covers it with whole items of the tail pool. A run of short items can turn the end of the slot into minutes of bumpers, which the channel guide reports.'
          : value === 'cut'
            ? `The next programme of the block airs cut at the boundary. When that would take more than ${cutMinutes} minutes off its end, the tail filler covers the slot instead.`
            : 'Nothing covers it. Players hold the last frame or idle until the next item, and the channel guide reports the hole.'}
      </FieldDescription>
    </Field>
  )
}
