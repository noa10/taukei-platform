import {acceptsStaffOrigin} from "./staff-origin"

if(!acceptsStaffOrigin(import.meta.env.VITE_TAUKEI_INSTALLATION_ID?.trim(),
  import.meta.env.VITE_TAUKEI_STAFF_HOST?.trim(),window.location.origin)){
  document.body.textContent="Staff access locked. Check the installation and staff address."
  throw new Error("Unexpected staff origin")
}
