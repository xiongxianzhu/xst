//! Only accept CPU sensors explicitly exposed by a local hardware monitor.
//! The standard ACPI "Computer" thermal zone need not be the processor.
use windows::{
    Win32::System::{
        Com::{
            CLSCTX_INPROC_SERVER, COINIT_MULTITHREADED, CoCreateInstance, CoInitializeEx,
            CoSetProxyBlanket, CoUninitialize, EOAC_NONE, RPC_C_AUTHN_LEVEL_CALL,
            RPC_C_IMP_LEVEL_IMPERSONATE,
        },
        Rpc::{RPC_C_AUTHN_WINNT, RPC_C_AUTHZ_NONE},
        Variant::{VARIANT, VariantClear, VariantToDouble},
        Wmi::{
            IWbemLocator, IWbemServices, WBEM_FLAG_FORWARD_ONLY, WBEM_FLAG_RETURN_IMMEDIATELY,
            WbemLocator,
        },
    },
    core::{BSTR, w},
};

pub(super) struct Sensors(Option<IWbemServices>);
impl Drop for Sensors {
    fn drop(&mut self) {
        self.0.take();
        // Created and dropped on the same dedicated sampling thread.
        unsafe { CoUninitialize() };
    }
}

impl Sensors {
    pub(super) fn open() -> Option<Self> {
        // All COM calls are local. Dropping the guard also balances early returns.
        unsafe {
            CoInitializeEx(None, COINIT_MULTITHREADED).ok().ok()?;
            let mut guard = Self(None);
            let locator: IWbemLocator =
                CoCreateInstance(&WbemLocator, None, CLSCTX_INPROC_SERVER).ok()?;
            let empty = BSTR::default();
            for namespace in [r"ROOT\LibreHardwareMonitor", r"ROOT\OpenHardwareMonitor"] {
                let Ok(service) = locator.ConnectServer(
                    &BSTR::from(namespace),
                    &empty,
                    &empty,
                    &empty,
                    0,
                    &empty,
                    None,
                ) else {
                    continue;
                };
                CoSetProxyBlanket(
                    &service,
                    RPC_C_AUTHN_WINNT,
                    RPC_C_AUTHZ_NONE,
                    None,
                    RPC_C_AUTHN_LEVEL_CALL,
                    RPC_C_IMP_LEVEL_IMPERSONATE,
                    None,
                    EOAC_NONE,
                )
                .ok()?;
                guard.0 = Some(service);
                return Some(guard);
            }
        }
        None
    }
    pub(super) fn peak(&self) -> Option<f32> {
        let service = self.0.as_ref()?;
        let query = BSTR::from(
            "SELECT Value FROM Sensor WHERE SensorType='Temperature' AND Identifier LIKE '%cpu%/temperature/%'",
        );
        // Next fills at most one object. Always release a successfully read VARIANT.
        unsafe {
            let rows = service
                .ExecQuery(
                    &BSTR::from("WQL"),
                    &query,
                    WBEM_FLAG_FORWARD_ONLY | WBEM_FLAG_RETURN_IMMEDIATELY,
                    None,
                )
                .ok()?;
            let mut best = None;
            for _ in 0..256 {
                let mut row = [None];
                let mut count = 0;
                if rows.Next(100, &mut row, &mut count).is_err() || count == 0 {
                    break;
                }
                let mut value = VARIANT::default();
                row[0]
                    .as_ref()?
                    .Get(w!("Value"), 0, &mut value, None, None)
                    .ok()?;
                let number = VariantToDouble(&value);
                VariantClear(&mut value).ok()?;
                if let Ok(t) = number
                    && super::valid_temperature(t as f32)
                {
                    best = Some(f32::max(best.unwrap_or(0.), t as f32));
                }
            }
            best
        }
    }
}
