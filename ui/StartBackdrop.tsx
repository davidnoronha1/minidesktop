import { Backdrop } from "./Backdrop";
import Topography from "./bits/Topography";

/** Behind the start cards. It moves only with the pointer, and then stops drawing: always moving took a third of a
 * laptop's GPU. The other hover effects keep it drawing for as long as the pointer is over the window. */
export const StartBackdrop = () => (
  <Backdrop opacity={0.5}>
    <Topography color="#6d7fd6" speed={0} morph={0} hoverEffect="light" />
  </Backdrop>
);
