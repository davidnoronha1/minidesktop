/** The Radix colour for a battery's charge. */
export const batteryColor = (percent: number) => (percent <= 10 ? "red" : percent <= 25 ? "amber" : undefined);
