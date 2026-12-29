import Foundation

enum Demo {
    static func uuid(_ i: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", i) }
    static let rules: [Row] =
        [
            ("Allow local DNS", "pass", "lan", "lan", "(self)", "TCP/UDP", "53", true, true),
            ("Block guest access to LAN", "block", "opt1", "opt1", "lan", "any", "", true, true),
            ("Web access for workstations", "pass", "lan", "Workstations", "any", "TCP", "443", true, false),
            ("Media devices to storage", "pass", "opt2", "Media", "192.168.1.25", "TCP", "445", false, false),
            ("Allow time synchronization", "pass", "opt2", "opt2", "(self)", "UDP", "123", true, false),
            ("Allow LAN outbound", "pass", "lan", "lan", "any", "any", "", true, false),
            ("Reject inbound requests", "reject", "wan", "any", "wanip", "TCP", "", true, true),
        ].enumerated().map { i, item in
            let (title, action, iface, src, dest, proto, port, enabled, log) = item
            return [
                "uuid": uuid(i + 1), "description": title, "action": action, "interface": iface, "source_net": src,
                "destination_net": dest, "protocol": proto, "destination_port": port, "ipprotocol": "inet",
                "direction": "in", "enabled": enabled ? "1" : "0", "log": log ? "1" : "0",
                "sequence": String((i + 1) * 100), "quick": "1",
            ]
        } + [
            [
                "is_automatic": "1", "legacy": "1", "description": "Default deny rule", "action": "block",
                "interface": "", "source_net": "any", "destination_net": "any", "enabled": "1", "log": "1",
            ],
            [
                "legacy": "1", "description": "Allow printer discovery", "action": "pass", "interface": "LAN",
                "source_net": "LAN", "destination_net": "224.0.0.251", "protocol": "udp", "destination_port": "5353",
                "enabled": "1",
            ],
        ]
    static let interfaces: [Row] = [
        [
            "identifier": "wan", "description": "WAN", "device": "igb0", "status": "up", "addr4": "192.0.2.2",
            "mtu": "1500", "media": "1000baseT",
        ],
        [
            "identifier": "lan", "description": "LAN", "device": "igb1", "status": "up", "addr4": "192.168.1.1",
            "mtu": "1500", "media": "2500baseT",
        ],
        [
            "identifier": "opt1", "description": "Guest", "device": "vlan01", "status": "up", "addr4": "192.168.20.1",
            "mtu": "1500", "media": "VLAN 20",
        ],
        [
            "identifier": "opt2", "description": "IoT", "device": "vlan02", "status": "up", "addr4": "192.168.30.1",
            "mtu": "1500", "media": "VLAN 30",
        ],
    ]
    static let devices: [Row] = [
        "MacBook Pro", "Office iMac", "Kitchen speaker", "Living room TV", "iPhone", "NAS", "Printer", "Home hub",
    ].enumerated().map { i, name in
        [
            "hostname": name, "ip": "192.168.\(i == 3 ? 30 : 1).\(20+i)", "mac": "02:00:00:00:01:0\(i)",
            "intf_description": i == 3 ? "IoT" : "LAN", "intf": i == 3 ? "vlan02" : "igb1",
            "manufacturer": i < 2 ? "Apple" : "Local device",
        ]
    }
    static let rows: [SectionID: [Row]] = [
        .overview: interfaces.enumerated().map { i, item in
            [
                "name": item["device"]!, "label": item["description"]!,
                "received-bytes": String(3_500_000_000 / (i + 1)), "sent-bytes": String(630_000_000 / (i + 1)),
            ]
        },
        .interfaces: interfaces, .rules: rules, .devices: devices,
        .gateways: [
            [
                "name": "WAN_DHCP", "address": "192.0.2.1", "status_translated": "Online", "delay": "8.4 ms",
                "loss": "0.0 %", "stddev": "1.2 ms",
            ],
            [
                "name": "WAN_DHCP6", "address": "fe80::1", "status_translated": "Online", "delay": "9.1 ms",
                "loss": "0.0 %", "stddev": "1.7 ms",
            ],
        ],
        .services: ["Unbound DNS", "Kea DHCPv4", "Network Time", "System Logging", "SSH"].map {
            ["name": $0, "id": $0, "running": $0 == "SSH" ? "0" : "1", "description": $0 + " service"]
        },
        .system: [
            [
                "name": "msense.local", "uptime": "14 days, 2 hours", "loadavg": "0.18, 0.26, 0.22", "used": "2840",
                "total": "8192", "used_frmt": "2.8 GB", "total_frmt": "8 GB", "versions": "OPNsense 26.1 • FreeBSD",
            ]
        ],
        .leases: devices.map {
            [
                "hostname": $0["hostname"]!, "hwaddr": $0["mac"]!, "address": $0["ip"]!,
                "if_descr": $0["intf_description"]!, "provider": "Dnsmasq",
            ]
        },
        .aliases: [
            [
                "uuid": uuid(101), "name": "Workstations", "type": "host", "content": "192.168.1.20,192.168.1.21",
                "enabled": "1", "description": "Home office computers",
            ],
            [
                "uuid": uuid(102), "name": "Media", "type": "network", "content": "192.168.30.0/24", "enabled": "1",
                "description": "Media and audio devices",
            ],
            [
                "uuid": uuid(103), "name": "Web_Ports", "type": "port", "content": "80,443", "enabled": "1",
                "description": "HTTP and HTTPS",
            ],
        ],
        .dns: [
            [
                "uuid": uuid(104), "domain": "home.arpa", "hostname": "storage", "server": "192.168.1.25", "rr": "A",
                "enabled": "1", "description": "Storage",
            ]
        ],
        .blocklists: [],
        .nat: [
            [
                "uuid": uuid(105), "descr": "Local web server", "interface": "wan", "target": "192.168.1.25",
                "destination.port": "443", "destination.network": "wanip", "disabled": "1", "protocol": "TCP", "pass": "rule",
            ]
        ],
        .outbound: [
            [
                "uuid": uuid(106), "description": "Translate guest network", "source_net": "opt1", "interface": "wan",
                "enabled": "1", "target": "wanip",
            ]
        ],
        .tunnels: [["provider": "WireGuard", "name": "Home", "status": "up", "type": "interface"]],
        .logs: (0..<32).map(log),
    ]
    static func log(_ i: Int) -> Row {
        let blocked = i % 3 == 0
        let time = Date().addingTimeInterval(Double(-i * 5)).formatted(date: .omitted, time: .standard)
        return [
            "__timestamp__": time, "action": blocked ? "block" : "pass", "interface": i % 8 == 3 ? "IoT" : "LAN", "dir": "in",
            "src": "192.168.\(i % 8 == 3 ? 30 : 1).\(20+i%8)", "dst": blocked ? "192.0.2.22" : "192.168.1.1",
            "dstport": blocked ? "443" : "53", "protoname": blocked ? "tcp" : "udp",
            "label": blocked ? "Default deny rule" : "Allow local DNS",
        ]
    }
    static func schema(_ resource: Resource, rows: [SectionID: [Row]]) -> FormSchema {
        var schema = FormSchema()
        schema.many = FormSchema.many(resource)
        let ifaces = interfaces.map { Choice($0["identifier"]!, $0["description"]!) }
        schema.networks =
            [Choice("any", "Any"), Choice("(self)", "This firewall")]
            + ifaces.flatMap { [Choice($0.id, $0.name + " network"), Choice($0.id + "ip", $0.name + " address")] }
        for alias in rows[.aliases] ?? [] {
            let name = alias.field("name")
            if alias["type"] == "port" {
                schema.ports.append(Choice(name, name))
            } else {
                schema.networks.append(Choice(name, name))
            }
        }
        schema.ports += [
            Choice("53", "DNS · 53"), Choice("80", "HTTP · 80"), Choice("443", "HTTPS · 443"),
            Choice("123", "NTP · 123"),
        ]
        schema.options = [
            "interface": ifaces + [Choice("wireguard", "WireGuard (Group)")],
            "action": [Choice("pass", "Pass"), Choice("block", "Block"), Choice("reject", "Reject")],
            "direction": [Choice("in", "Inbound"), Choice("out", "Outbound"), Choice("any", "Both")],
            "protocol": ["any", "TCP", "UDP", "TCP/UDP", "ICMP", "IPv6-ICMP", "GRE", "ESP"].map { Choice($0, $0) },
            "ipprotocol": [Choice("inet", "IPv4"), Choice("inet6", "IPv6"), Choice("inet46", "IPv4 + IPv6")],
            "statetype": [Choice("keep", "Keep state"), Choice("none", "No state")],
        ]
        let seq = (rows[resource.section]?.compactMap { Int($0["sequence"] ?? "") }.max() ?? 0) + 100
        switch resource {
        case .rule:
            schema.values = [
                "enabled": "1", "description": "", "action": "pass", "interface": "", "direction": "in",
                "source_net": "any", "source_port": "", "source_not": "0", "destination_net": "any",
                "destination_not": "0", "destination_port": "", "log": "0", "quick": "1", "protocol": "any",
                "ipprotocol": "inet", "sequence": String(seq), "interfacenot": "0", "statetype": "keep", "tag": "",
                "tagged": "", "statetimeout": "", "max": "", "max-src-conn": "",
            ]
        case .alias:
            schema.values = ["enabled": "1", "name": "", "type": "host", "content": "", "description": ""]
            schema.options["type"] = ["host", "network", "port", "mac", "networkgroup"].map {
                Choice($0, $0.capitalized)
            }
        case .host:
            schema.values = [
                "enabled": "1", "hostname": "", "domain": "", "server": "", "description": "", "rr": "A", "ttl": "",
                "addptr": "0",
            ]
            schema.options["rr"] = ["A", "AAAA", "MX", "TXT"].map { Choice($0, $0) }
        case .blocklist:
            schema.values = [
                "enabled": "1", "description": "", "type": "", "lists": "", "allowlists": "", "blocklists": "",
                "wildcards": "", "source_nets": "", "address": "", "nxdomain": "0", "cache_ttl": "72000",
            ]
            schema.options["type"] = [
                ("ag", "AdGuard List"), ("el", "EasyList"), ("ep", "EasyPrivacy"), ("sb", "Steven Black List"),
                ("yy", "YoYo List"), ("hgz001", "LIGHT - Relaxed Blocking"),
                ("hgz002", "NORMAL - Relaxed/Balanced Blocking"), ("hgz003", "PRO - Balanced Blocking"),
                ("hgz005", "PRO++ - Balanced/Aggressive Blocking"), ("hgz007", "ULTIMATE - Aggressive Blocking"),
                ("oisd0", "Ads Blocklist"), ("oisd1", "Big Blocklist (incl. Ads)"),
                ("hgz011", "Threat Intelligence Feeds"), ("hgz009", "Fake - scams / fakes"), ("hgz010", "Pop-Up Ads"),
            ].map { Choice($0.0, $0.1) }
        case .forward:
            schema.values = [
                "disabled": "0", "descr": "", "interface": "wan", "target": "", "destination.port": "",
                "destination.network": "wanip", "protocol": "TCP", "local-port": "", "log": "0", "pass": "",
            ]
            schema.options["pass"] = [Choice("", "Manual"), Choice("rule", "Register rule"), Choice("pass", "Pass")]
        case .outbound:
            schema.values = [
                "enabled": "1", "description": "", "source_net": "", "interface": "wan", "target": "wanip",
                "protocol": "any", "sequence": String(seq),
            ]
        }
        return schema
    }
    static func samples(_ index: Int = 0) -> [Sample] {
        let now = Date()
        return (0..<60).map { i in
            let t = Double(i + index * 9)
            let down = max(
                1, 45 + 18 * sin(t / 4) + 10 * cos(t / 2) + 8 * sin(t * 1.4) + 26 * pow(max(0, sin(t * 0.41)), 6))
            return Sample(
                id: now.addingTimeInterval((Double(i) - 59) * 10), incoming: down,
                outgoing: 9 + 4 * cos(t / 3) + 2 * sin(t))
        }
    }
}
