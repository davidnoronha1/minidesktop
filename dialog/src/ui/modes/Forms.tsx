import { Button, Grid, Select, Text, TextField } from "@radix-ui/themes";
import { CancelButton, focus, Frame, Label } from "../Frame";

// The options are numbered, because Radix doesn't take an empty string as a value.
function Combo({ id, options }: { id: string; options: string[] }) {
  return (
    <Select.Root name={id} defaultValue={options.length ? "0" : undefined}>
      <Select.Trigger id={id} />
      <Select.Content>
        {options.map((label, i) => (
          <Select.Item key={i} value={String(i)}>
            {label}
          </Select.Item>
        ))}
      </Select.Content>
    </Select.Root>
  );
}

function Field({ id, field, first }: any) {
  return (
    <>
      <Text as="label" size="2" htmlFor={id}>
        {field.label}
      </Text>
      {field.kind === "combo" ? (
        <Combo id={id} options={field.combo_values ?? []} />
      ) : (
        <TextField.Root
          ref={first ? focus : undefined}
          id={id}
          name={id}
          type={field.kind === "password" ? "password" : "text"}
          autoComplete="off"
        />
      )}
    </>
  );
}

export function Forms({ spec }: any) {
  const fields = spec.form_fields ?? [];
  const values = (form: FormData) =>
    fields.map((field: any, i: number) => {
      const value = form.get(`f_${i}`) as string;
      return field.kind === "combo" ? (field.combo_values?.[value] ?? "") : value;
    });
  return (
    <Frame
      values={values}
      buttons={
        <>
          <CancelButton />
          <Button>OK</Button>
        </>
      }
    >
      {spec.text && <Label>{spec.text}</Label>}
      <Grid columns="auto 1fr" gapX="3" gapY="2" align="center" data-testid="form">
        {fields.map((field: any, i: number) => (
          <Field key={i} id={`f_${i}`} field={field} first={i === 0} />
        ))}
      </Grid>
    </Frame>
  );
}
