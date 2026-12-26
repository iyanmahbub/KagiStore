# Device verification records

One file per recorded run on real hardware. `scripts/check_site_data.py` only accepts
a registry entry that claims `validation.device_verified` if its evidence path lives here.

This directory is empty. That is the honest state of this build: nothing in the
installation registry has been executed on a device by anyone who committed a record
of it, so no method claims verification.
