export const json = (value: unknown) => JSON.stringify(value);
export const words = (values: string[]) => values.join(" ");
export const snake = (name: string) => name.replace(/[A-Z]/g, letter => "_" + letter.toLowerCase());
