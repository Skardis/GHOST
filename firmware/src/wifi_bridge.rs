use core::sync::atomic::{AtomicBool, AtomicU32, AtomicU8, Ordering};
use embassy_futures::{
    join::join3,
    select::{select, Either},
};
use embassy_net::{
    tcp::TcpSocket,
    udp::{PacketMetadata, UdpSocket},
    Config as NetConfig, IpAddress, Ipv4Address, Ipv4Cidr, StackResources, StaticConfigV4,
};
use embassy_sync::{
    blocking_mutex::raw::CriticalSectionRawMutex,
    channel::Channel,
    mutex::Mutex,
    signal::Signal,
};
use embassy_time::{with_timeout, Duration, Timer};
use esp_hal::{peripherals::WIFI, rng::Rng};
use esp_radio::wifi::{
    ap::AccessPointConfig, AuthenticationMethodConfig, Config as WifiConfig, Interface,
    WifiController,
};
use ghost_proto::command::DriveMode;
use heapless::String as HeaplessString;

pub static DRIVE_MODE: AtomicU8 = AtomicU8::new(0); // 0=Off, 1=InternalFlash, 2=DirectWifi
pub static DRIVE_MEDIA_CHANGED: AtomicBool = AtomicBool::new(false);
pub static WIFI_BRIDGE_READY: AtomicBool = AtomicBool::new(false);
pub static WIFI_CLIENT_CONNECTED: AtomicBool = AtomicBool::new(false);
pub static DIRECT_DISK_SECTORS: AtomicU32 = AtomicU32::new(131_072); // Default 64 MiB

pub static WIFI_MODE_SIGNAL: Signal<CriticalSectionRawMutex, ()> = Signal::new();

#[derive(Clone, Default)]
pub struct DriveCredentials {
    pub ssid: HeaplessString<32>,
    pub pass: HeaplessString<32>,
    pub token: [u8; 16],
}

pub static DRIVE_CREDS: Mutex<CriticalSectionRawMutex, DriveCredentials> =
    Mutex::new(DriveCredentials {
        ssid: HeaplessString::new(),
        pass: HeaplessString::new(),
        token: [0u8; 16],
    });

/// Synchronous single-flight RPC bridge between `usb_msc_task` and `wifi_bridge_task`.
#[derive(Clone, Copy)]
pub struct BridgeSectorReq {
    pub is_write: bool,
    pub lba: u32,
    pub count: u16,
}

pub static BRIDGE_REQ_CH: Channel<CriticalSectionRawMutex, BridgeSectorReq, 1> = Channel::new();
pub static BRIDGE_RSP_SIG: Signal<CriticalSectionRawMutex, bool> = Signal::new();
pub static BRIDGE_SECTOR_BUF: Mutex<CriticalSectionRawMutex, [u8; 4096]> = Mutex::new([0u8; 4096]);

pub fn set_drive_mode_runtime(mode: DriveMode, disk_size_mb: u16) {
    let mb = (disk_size_mb as u32).clamp(16, 512);
    if mode == DriveMode::DirectWifi {
        DIRECT_DISK_SECTORS.store(mb * 2048, Ordering::Release);
    }
    let prev = DRIVE_MODE.swap(mode as u8, Ordering::AcqRel);
    DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
    if mode != DriveMode::DirectWifi {
        WIFI_BRIDGE_READY.store(false, Ordering::Release);
        WIFI_CLIENT_CONNECTED.store(false, Ordering::Release);
    }
    WIFI_MODE_SIGNAL.signal(());
    if (prev == DriveMode::Off as u8) != (mode == DriveMode::Off) {
        crate::usb_hid::signal_usb_reenumerate();
    }
}

#[embassy_executor::task]
pub async fn wifi_bridge_task(mut wifi: WIFI<'static>) -> ! {
    let rng = Rng::new();

    loop {
        if DRIVE_MODE.load(Ordering::Acquire) != DriveMode::DirectWifi as u8 {
            WIFI_BRIDGE_READY.store(false, Ordering::Release);
            WIFI_CLIENT_CONNECTED.store(false, Ordering::Release);
            WIFI_MODE_SIGNAL.wait().await;
            continue;
        }

        // Generate fresh ephemeral WPA2 SoftAP credentials & 16-byte bridge auth token
        let mut raw_rand = [0u8; 32];
        rng.read(&mut raw_rand);
        let ssid = make_ssid(&raw_rand[0..2]);
        let pass = make_password(&raw_rand[2..18]);
        let mut token = [0u8; 16];
        token.copy_from_slice(&raw_rand[16..32]);
        {
            let mut creds = DRIVE_CREDS.lock().await;
            creds.ssid = ssid.clone();
            creds.pass = pass.clone();
            creds.token = token;
        }

        let mut controller = match WifiController::new(wifi.reborrow(), Default::default()) {
            Ok(c) => c,
            Err(e) => {
                log::warn!("WifiController init error: {:?}", e);
                Timer::after(Duration::from_millis(500)).await;
                continue;
            }
        };

        let ap_conf = AccessPointConfig::default()
            .with_ssid(ssid.as_str().try_into().unwrap())
            .with_channel(6)
            .with_authentication(AuthenticationMethodConfig::Wpa2Personal(
                pass.as_str().try_into().unwrap(),
            ));

        if let Err(e) = controller.set_config(&WifiConfig::AccessPoint(ap_conf)) {
            log::warn!("SoftAP set_config error: {:?}", e);
            drop(controller);
            Timer::after(Duration::from_millis(500)).await;
            continue;
        }

        let Some(iface) = Interface::try_access_point() else {
            log::warn!("SoftAP interface busy");
            drop(controller);
            Timer::after(Duration::from_millis(500)).await;
            continue;
        };

        let mut res = alloc::boxed::Box::new(StackResources::<4>::new());
        let net_cfg = NetConfig::ipv4_static(StaticConfigV4 {
            address: Ipv4Cidr::new(Ipv4Address::new(192, 168, 4, 1), 24),
            gateway: None,
            dns_servers: Default::default(),
        });
        let seed = u64::from_le_bytes([
            raw_rand[0], raw_rand[1], raw_rand[2], raw_rand[3], raw_rand[4], raw_rand[5],
            raw_rand[6], raw_rand[7],
        ]);
        let (stack, mut runner) = embassy_net::new(iface, net_cfg, res.as_mut(), seed);

        WIFI_BRIDGE_READY.store(true, Ordering::Release);
        log::info!("GHOST Wi-Fi SoftAP active: {}", ssid.as_str());

        let exit_fut = async {
            loop {
                WIFI_MODE_SIGNAL.wait().await;
                if DRIVE_MODE.load(Ordering::Acquire) != DriveMode::DirectWifi as u8 {
                    break;
                }
            }
        };

        let bridge_fut = join3(
            runner.run(),
            dhcp_server_loop(stack),
            tcp_bridge_loop(stack, token),
        );

        match select(bridge_fut, exit_fut).await {
            Either::First(_) | Either::Second(_) => {
                WIFI_BRIDGE_READY.store(false, Ordering::Release);
                WIFI_CLIENT_CONNECTED.store(false, Ordering::Release);
                DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
                if BRIDGE_RSP_SIG.signaled() {
                    let _ = BRIDGE_RSP_SIG.try_take();
                }
                BRIDGE_RSP_SIG.signal(false);
                log::info!("GHOST Wi-Fi SoftAP stopped");
            }
        }
        // Dropping `runner` (owning `Interface`) + `controller` releases Wi-Fi RAM cleanly.
        drop(controller);
        Timer::after(Duration::from_millis(100)).await;
    }
}

async fn tcp_bridge_loop(stack: embassy_net::Stack<'_>, expected_token: [u8; 16]) {
    let mut rx_buf = alloc::vec![0u8; 8192];
    let mut tx_buf = alloc::vec![0u8; 8192];

    loop {
        if DRIVE_MODE.load(Ordering::Acquire) != DriveMode::DirectWifi as u8 {
            return;
        }
        let mut sock = TcpSocket::new(stack, &mut rx_buf, &mut tx_buf);
        sock.set_keep_alive(Some(Duration::from_secs(5)));
        sock.set_timeout(Some(Duration::from_secs(20)));

        if sock.accept(7777).await.is_err() {
            Timer::after(Duration::from_millis(100)).await;
            continue;
        }

        // Expect auth frame: b"GHBR" (4) + token (16) = 20 bytes
        let mut auth = [0u8; 20];
        if read_exact(&mut sock, &mut auth).await.is_err() {
            sock.abort();
            continue;
        }
        if &auth[0..4] != b"GHBR" || auth[4..20] != expected_token {
            sock.abort();
            continue;
        }
        if write_all(&mut sock, b"OK\0\0").await.is_err() {
            sock.abort();
            continue;
        }

        WIFI_CLIENT_CONNECTED.store(true, Ordering::Release);
        DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
        log::info!("Wi-Fi USB bridge phone connected");

        // Drain any stale request
        while let Ok(_) = BRIDGE_REQ_CH.try_receive() {}

        loop {
            let req = BRIDGE_REQ_CH.receive().await;
            let count = (req.count as usize).min(8);
            let byte_len = count * 512;

            let mut hdr = [0u8; 7];
            hdr[0] = if req.is_write { 0x02 } else { 0x01 };
            hdr[1..5].copy_from_slice(&req.lba.to_le_bytes());
            hdr[5..7].copy_from_slice(&(count as u16).to_le_bytes());

            let ok = if write_all(&mut sock, &hdr).await.is_err() {
                false
            } else if req.is_write {
                let send_ok = {
                    let data = BRIDGE_SECTOR_BUF.lock().await;
                    write_all(&mut sock, &data[..byte_len]).await.is_ok()
                };
                if !send_ok {
                    false
                } else {
                    let mut ack = [0u8; 1];
                    matches!(
                        with_timeout(Duration::from_secs(6), read_exact(&mut sock, &mut ack)).await,
                        Ok(Ok(())) if ack[0] == 0x00
                    )
                }
            } else {
                let mut status = [0u8; 1];
                let hdr_ok = matches!(
                    with_timeout(Duration::from_secs(6), read_exact(&mut sock, &mut status)).await,
                    Ok(Ok(())) if status[0] == 0x00
                );
                if !hdr_ok {
                    false
                } else {
                    let mut data = BRIDGE_SECTOR_BUF.lock().await;
                    matches!(
                        with_timeout(Duration::from_secs(6), read_exact(&mut sock, &mut data[..byte_len])).await,
                        Ok(Ok(()))
                    )
                }
            };

            BRIDGE_RSP_SIG.signal(ok);
            if !ok {
                break;
            }
        }

        WIFI_CLIENT_CONNECTED.store(false, Ordering::Release);
        DRIVE_MEDIA_CHANGED.store(true, Ordering::Release);
        sock.abort();
        log::info!("Wi-Fi USB bridge disconnected");
    }
}

/// Minimal RFC 2131 UDP DHCP responder assigning `192.168.4.2 / 255.255.255.0`.
async fn dhcp_server_loop(stack: embassy_net::Stack<'_>) {
    let mut rx_meta = [PacketMetadata::EMPTY; 4];
    let mut tx_meta = [PacketMetadata::EMPTY; 4];
    let mut rx_buf = [0u8; 600];
    let mut tx_buf = [0u8; 600];

    let mut sock = UdpSocket::new(stack, &mut rx_meta, &mut rx_buf, &mut tx_meta, &mut tx_buf);
    if sock.bind(67).is_err() {
        return;
    }

    let mut pkt = [0u8; 576];
    let mut reply = [0u8; 320];

    loop {
        let Ok((n, _src)) = sock.recv_from(&mut pkt).await else {
            Timer::after(Duration::from_millis(50)).await;
            continue;
        };
        if n < 244 || pkt[0] != 1 || pkt[236..240] != [99, 130, 83, 99] {
            continue;
        }

        // Parse DHCP option 53 (Message Type)
        let mut msg_type = 0u8;
        let mut i = 240;
        while i < n {
            let opt = pkt[i];
            if opt == 255 {
                break;
            }
            if opt == 0 {
                i += 1;
                continue;
            }
            if i + 1 >= n {
                break;
            }
            let len = pkt[i + 1] as usize;
            if opt == 53 && len >= 1 && i + 2 < n {
                msg_type = pkt[i + 2];
                break;
            }
            i += 2 + len;
        }

        let rsp_type = match msg_type {
            1 => 2u8, // DISCOVER -> OFFER
            3 => 5u8, // REQUEST -> ACK
            _ => continue,
        };

        reply.fill(0);
        reply[0] = 2; // BOOTREPLY
        reply[1] = pkt[1];
        reply[2] = pkt[2];
        reply[4..8].copy_from_slice(&pkt[4..8]); // xid
        reply[10..12].copy_from_slice(&[0x80, 0x00]); // Broadcast reply flag
        reply[16..20].copy_from_slice(&[192, 168, 4, 2]); // yiaddr
        reply[20..24].copy_from_slice(&[192, 168, 4, 1]); // siaddr
        reply[28..44].copy_from_slice(&pkt[28..44]); // chaddr
        reply[236..240].copy_from_slice(&[99, 130, 83, 99]); // Magic cookie

        let opts: &[u8] = &[
            53, 1, rsp_type,
            54, 4, 192, 168, 4, 1,
            51, 4, 0, 0, 14, 16,
            1, 4, 255, 255, 255, 0,
            3, 4, 192, 168, 4, 1,
            255,
        ];
        reply[240..240 + opts.len()].copy_from_slice(opts);
        let _ = sock
            .send_to(&reply[..240 + opts.len()], (IpAddress::Ipv4(Ipv4Address::BROADCAST), 68))
            .await;
    }
}

async fn read_exact(sock: &mut TcpSocket<'_>, mut buf: &mut [u8]) -> Result<(), ()> {
    while !buf.is_empty() {
        match sock.read(buf).await {
            Ok(0) | Err(_) => return Err(()),
            Ok(n) => buf = &mut buf[n..],
        }
    }
    Ok(())
}

async fn write_all(sock: &mut TcpSocket<'_>, mut buf: &[u8]) -> Result<(), ()> {
    while !buf.is_empty() {
        match sock.write(buf).await {
            Ok(0) | Err(_) => return Err(()),
            Ok(n) => buf = &buf[n..],
        }
    }
    sock.flush().await.map_err(|_| ())
}

fn make_ssid(bytes: &[u8]) -> HeaplessString<32> {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut s = HeaplessString::new();
    let _ = s.push_str("GHOST-");
    for &b in bytes {
        let _ = s.push(HEX[(b >> 4) as usize] as char);
        let _ = s.push(HEX[(b & 0x0F) as usize] as char);
    }
    s
}

fn make_password(bytes: &[u8]) -> HeaplessString<32> {
    const ALPHA: &[u8] = b"ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789";
    let mut s = HeaplessString::new();
    for &b in bytes.iter().take(16) {
        let ch = ALPHA[(b as usize) % ALPHA.len()] as char;
        let _ = s.push(ch);
    }
    s
}
