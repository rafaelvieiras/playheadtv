import { Checkbox } from '@/components/ui/checkbox'
import { Field, FieldDescription } from '@/components/ui/field'

interface BlockAutoFitFieldProps {
  value: boolean
  onChange: (value: boolean) => void
  idPrefix: string
}

// Whether the materializer may give breaks up beyond what fitting the current
// programme requires, when doing so fits one more whole programme in the slot
// (issue #162). Off by default: the authored breaks keep their meaning, and the
// channel guide reports either way when a slot needed fewer than it was given.
export function BlockAutoFitField({ value, onChange, idPrefix }: BlockAutoFitFieldProps) {
  return (
    <Field>
      <label className="flex items-center gap-2 text-sm font-medium" htmlFor={`${idPrefix}-auto-fit`}>
        <Checkbox
          id={`${idPrefix}-auto-fit`}
          data-testid={`${idPrefix}-auto-fit`}
          checked={value}
          onCheckedChange={(v) => onChange(v === true)}
        />
        Give breaks up to fit another programme
      </label>
      <FieldDescription>
        Off, a programme that does not fit with the breaks it was given loses its own breaks and no more. On, the block
        may also give up the midroll before the next programme and even its postroll sign-off — never its preroll — when
        that alone is what fits one more programme. The programme itself always airs whole.
      </FieldDescription>
    </Field>
  )
}
