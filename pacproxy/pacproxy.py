#!/usr/bin/env python3
"""pacproxy.py —— 复现 gfw-pac PAC 路由逻辑的本地转发代理，支持 HTTP 与透明劫持两种模式。

读取渲染合并后的规则文件（deploy 渲染期生成），启动时预计算路由表，运行期只做查表与转发。

用法:
    python3 pacproxy.py                          # 默认: HTTP 双栈监听 127.0.0.1 / [::1]:6045
    python3 pacproxy.py --listen 6046            # 换监听端口
    python3 pacproxy.py --upstream 127.0.0.1:7890
    python3 pacproxy.py --rules-dir ~/my/rules   # 换规则目录（默认 ~/.config/pacproxy）
    python3 pacproxy.py --transparent            # 透明劫持: 监听 127.0.0.1:6045, 由 iptables REDIRECT 注入, 需 root
"""

from __future__ import annotations

import argparse
import asyncio
import functools
import ipaddress
import logging
import logging.handlers
import socket
import struct
from dataclasses import dataclass
from pathlib import Path
from typing import Literal, TypeAlias
from urllib.parse import urlsplit

DEFAULT_LISTEN_HOSTS = ("127.0.0.1", "::1")
DEFAULT_LISTEN_PORT = 6045
DEFAULT_UPSTREAM_HOST = "127.0.0.1"
DEFAULT_UPSTREAM_PORT = 9910
DEFAULT_UPSTREAM = f"{DEFAULT_UPSTREAM_HOST}:{DEFAULT_UPSTREAM_PORT}"
try:
    DEFAULT_RULES_DIR = Path.home() / ".config" / "pacproxy"
except RuntimeError:
    # Android su 会话无 HOME/PASSWORD，Path.home() 抛 "Could not determine home directory"。
    # 模块场景 --rules-dir/自定义环境总会显式传入，这里仅作兜底默认值。
    DEFAULT_RULES_DIR = Path("/nonexistent/pacproxy-rules")

# Linux 特有：iptables REDIRECT 劫持后原始目标地址的 getsockopt 选项（macOS 无此特性）
SO_ORIGINAL_DST = 80

Decision: TypeAlias = Literal["direct", "proxy"]

logger = logging.getLogger("pacproxy")


@dataclass(frozen=True)
class Rules:
    """启动时从 gfw-pac 源文件预计算出的静态路由表。"""

    direct_domains: frozenset[str]
    proxy_domains: frozenset[str]
    direct_groups: dict[int, frozenset[str]]
    proxy_groups: dict[int, frozenset[str]]
    local_tlds: frozenset[str]
    cn_v4: dict[int, frozenset[int]]
    cn_v6: dict[int, frozenset[int]]


@dataclass(frozen=True)
class ProxyConfig:
    """代理运行参数，全部可用 CLI 覆盖。"""

    listen_hosts: tuple[str, ...] = DEFAULT_LISTEN_HOSTS
    listen_port: int = DEFAULT_LISTEN_PORT
    upstream_host: str = DEFAULT_UPSTREAM_HOST
    upstream_port: int = DEFAULT_UPSTREAM_PORT
    rules_dir: Path = DEFAULT_RULES_DIR
    override_dir: Path | None = None
    transparent: bool = False
    verbose: bool = False
    log_path: Path | None = None

    @property
    def rule_files(self) -> dict[str, Path]:
        """渲染合并后的四份规则文件路径（deploy 渲染期生成）。

        叠加目录（override_dir）存在同名文件时，决策时按“主文件 + 叠加文件”合并
        读取（override 追加，去重保序见 _merged_lines），保证用户自定义规则可随改随生效。
        """

        def layered(name: str) -> Path:
            return self.rules_dir / name

        paths = {
            "direct": layered("direct-domains.txt"),
            "proxy": layered("proxy-domains.txt"),
            "tlds": layered("local-tlds.txt"),
            "cidrs": layered("cidrs-cn.txt"),
        }
        if self.override_dir is not None:
            paths["direct_ov"] = self.override_dir / "direct-domains.txt"
            paths["proxy_ov"] = self.override_dir / "proxy-domains.txt"
        return paths


def _setup_logging(verbose: bool, log_path: Path | None) -> None:
    """配置日志级别与输出目标。"""

    level = logging.DEBUG if verbose else logging.INFO

    handler: logging.Handler
    if log_path is not None:
        handler = logging.handlers.RotatingFileHandler(
            log_path, maxBytes=5 * 1024 * 1024, backupCount=3, encoding="utf-8"
        )
    else:
        handler = logging.StreamHandler()

    handler.setFormatter(
        logging.Formatter("%(asctime)s %(levelname)s %(message)s", datefmt="%H:%M:%S")
    )

    logger.setLevel(level)
    logger.addHandler(handler)


def _read_lines(path: Path) -> list[str]:
    """读取纯文本行，忽略空行；文件缺失时返回空列表。"""

    if not path.exists():
        return []

    return [
        line.strip()
        for line in path.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]


def _group_by_length(domains: list[str]) -> dict[int, frozenset[str]]:
    """按域名长度分组，实现 O(1) 后缀匹配。"""

    groups: dict[int, set[str]] = {}
    for domain in domains:
        groups.setdefault(len(domain), set()).add(domain)

    return {
        length: frozenset(domains_at_length)
        for length, domains_at_length in groups.items()
    }


def _match_suffix(
    host: str,
    exact_domains: frozenset[str],
    groups: dict[int, frozenset[str]],
) -> bool:
    """判断 host 是否命中某个域名或其子域名。"""

    if host in exact_domains:
        return True

    for length, domains in groups.items():
        if (
            len(host) > length
            and host[-length - 1] == "."
            and host[-length:] in domains
        ):
            return True

    return False


def _is_private_literal(host: str) -> bool:
    """按 ipaddress 语义判断 host 是否为 IP 字面量且属于私网/回环/链路本地/未指定地址。

    非 IP 字面量（域名）返回 False，不会误判 "10.0.0.1.evil.com" 这类伪装域名。
    """

    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        return False

    return (
        address.is_private
        or address.is_loopback
        or address.is_link_local
        or address.is_unspecified
    )


def _normalize_decision_host(host: str) -> str:
    """规范化决策用 host：去掉端口和 IPv6 方括号，保留 IPv6 冒号。

    Args:
        host (str): URL/CONNECT 中的主机名，可能带端口或是 `[IPv6]` 形式。

    Returns:
        str: 小写、无端口、无方括号的主机名；裸 IPv6 保留全部分组。
    """

    host = host.strip()
    if not host:
        return ""

    host = host.replace("%25", "%")

    # 内部表示不要求 IPv6 方括号。
    try:
        ipaddress.ip_address(host)
    except ValueError:
        pass
    else:
        return host.lower()

    try:
        parsed = urlsplit(f"//{host}")
    except ValueError:
        return host.lower()

    return (parsed.hostname or host).replace("%25", "%").lower()


def _split_authority(authority: str, default_port: int = 443) -> tuple[str, int]:
    """解析 CONNECT authority，支持 hostname、hostname:port 和 [IPv6]:port。

    IPv6 必须带方括号：CONNECT authority 的裸 IPv6 与端口有歧义，按 RFC 拒绝。

    Args:
        authority (str): CONNECT 请求行中的 authority。
        default_port (int): 未显式给出端口时的默认值。

    Returns:
        tuple[str, int]: 去掉方括号的主机名与端口；缺省端口为 `default_port`。

    Raises:
        ValueError: authority 为空、格式错误或端口非法。
    """

    authority = authority.strip()
    if not authority:
        raise ValueError("空的 CONNECT authority")
    if authority.endswith(":"):
        raise ValueError(f"端口为空: {authority}")

    try:
        parsed = urlsplit(f"//{authority}")
        host = parsed.hostname
        port = parsed.port
    except ValueError as exc:
        raise ValueError(f"非法的 authority: {authority}") from exc

    if (
        not host
        or parsed.username is not None
        or parsed.password is not None
        or parsed.path
        or parsed.query
        or parsed.fragment
    ):
        raise ValueError(f"非法的 authority: {authority}")

    # RFC 6874 的 zone id 在 URI 中写作 %25，socket 需要裸 %。
    host = host.replace("%25", "%")

    resolved_port = default_port if port is None else port
    if not 1 <= resolved_port <= 65535:
        raise ValueError(f"端口超出范围: {resolved_port}")

    return host, resolved_port


def _format_authority(host: str, port: int) -> str:
    """格式化 CONNECT/Host 用的 authority，IPv6 自动补方括号。"""

    if ":" in host:
        return f"[{host}]:{port}"
    return f"{host}:{port}"


def _parse_listen_hosts(value: str) -> tuple[str, ...]:
    """解析逗号分隔的监听地址，支持 `[IPv6]` 写法并去重。"""

    hosts: list[str] = []
    for item in value.split(","):
        host = item.strip()
        if host.startswith("[") and host.endswith("]"):
            host = host[1:-1]
        if host and host not in hosts:
            hosts.append(host)

    if not hosts:
        raise ValueError("监听地址不能为空")
    return tuple(hosts)


def _is_ipv4_literal(host: str) -> bool:
    """判断是否为 IPv4 字面量，透明模式只接受这种监听地址。"""

    try:
        return ipaddress.ip_address(host).version == 4
    except ValueError:
        return False


def _transparent_listen_host(host: str) -> str | None:
    """把透明模式的监听地址归一到 IPv4；不支持的名字返回 None。"""

    if host.lower() == "localhost":
        return "127.0.0.1"
    if _is_ipv4_literal(host):
        return host
    return None


def _in_cn(
    ip_int: int,
    bit_width: int,
    v4: dict[int, frozenset[int]],
    v6: dict[int, frozenset[int]],
) -> bool:
    """按二进制前缀判断 IP 是否落在任一中国网段，等价于 PAC 的 radixTree。

    IPv4/IPv6 分表存储，按 bit_width 选表，避免跨族前缀长度撞键误判。

    Args:
        ip_int (int): 待判断地址的整数表示。
        bit_width (int): 地址位宽，IPv4=32、IPv6=128，用于选表与移位。
        v4 (dict[int, frozenset[int]]): IPv4 网段表，prefixlen -> 网络地址集合。
        v6 (dict[int, frozenset[int]]): IPv6 网段表，prefixlen -> 网络地址集合。

    Returns:
        bool: IP 落在任一中国网段时返回 True。
    """

    networks = v4 if bit_width == 32 else v6

    for prefix_len in networks:
        if (ip_int >> (bit_width - prefix_len)) in networks[prefix_len]:
            return True

    return False


class RuleStore:
    """持有路由表，处理规则文件变更热载，并按 host 缓存决策。

    规则文件由 deploy 渲染期合并生成（官方 gfw-pac + 本地覆盖层），
    本类只读渲染后的单一来源；文件 mtime 变更时热载。
    """

    def __init__(
        self,
        paths: dict[str, Path],
    ) -> None:
        self._paths = paths
        self._rules = self._load()
        self._mtime = self._snapshot_mtime()
        self._decision_cache: dict[str, Decision] = {}

    def _snapshot_mtime(self) -> dict[str, float]:
        """记录各源文件 mtime（缺失文件跳过），用于检测手动更新。"""

        return {
            name: path.stat().st_mtime
            for name, path in self._paths.items()
            if path.exists()
        }

    def _merged_lines(self, name: str) -> list[str]:
        """读取单份规则文件，去重保序；文件缺失时为空。

        叠加规则存在（_ov 后缀 key）时一并读取合并；主文件优先，叠加追加。
        """

        lines = list(dict.fromkeys(_read_lines(self._paths[name])))
        ov_key = f"{name}_ov"
        if ov_key in self._paths:
            lines += [
                line for line in _read_lines(self._paths[ov_key]) if line not in lines
            ]
        return lines

    def _load(self) -> Rules:
        """读取两份域名源与其余源文件，构建域名分组与 CIDR 前缀表。"""

        direct = self._merged_lines("direct")
        proxy = self._merged_lines("proxy")
        local_tlds = _read_lines(self._paths["tlds"])

        # 按前缀长度分桶，运行时按地址族选表。
        cn_v4: dict[int, set[int]] = {}
        cn_v6: dict[int, set[int]] = {}
        for cidr in _read_lines(self._paths["cidrs"]):
            network = ipaddress.ip_network(cidr, strict=False)
            prefix_bits = int(network.network_address) >> (
                network.max_prefixlen - network.prefixlen
            )
            bucket = cn_v4 if network.version == 4 else cn_v6
            bucket.setdefault(network.prefixlen, set()).add(prefix_bits)

        logger.info(
            "规则加载: %d 直连域名, %d 代理域名, %d 本地TLD, %d CIDR 前缀",
            len(direct),
            len(proxy),
            len(local_tlds),
            sum(len(addresses) for addresses in cn_v4.values())
            + sum(len(addresses) for addresses in cn_v6.values()),
        )

        return Rules(
            direct_domains=frozenset(direct),
            proxy_domains=frozenset(proxy),
            direct_groups=_group_by_length(direct),
            proxy_groups=_group_by_length(proxy),
            local_tlds=frozenset(local_tlds),
            cn_v4={prefix: frozenset(addresses) for prefix, addresses in cn_v4.items()},
            cn_v6={prefix: frozenset(addresses) for prefix, addresses in cn_v6.items()},
        )

    def refresh(self) -> None:
        """源文件 mtime 变化时重建路由表并清空决策缓存。"""

        current = self._snapshot_mtime()
        if current == self._mtime:
            return

        self._rules = self._load()
        self._mtime = current
        self._decision_cache.clear()

        logger.info("规则文件变更, 已热载, 决策缓存已清空")

    async def decide(self, host: str) -> Decision:
        """返回 host 的路由决策，结果按 host 缓存避免重复 DNS 查询。

        Args:
            host (str): 目标主机名，可能带端口。

        Returns:
            Decision: `direct` 或 `proxy`。
        """

        host = _normalize_decision_host(host)

        if host in self._decision_cache:
            logger.debug("决策缓存 hit: %s -> %s", host, self._decision_cache[host])
        else:
            self._decision_cache[host] = await self._decide_host(host)
            logger.debug("决策缓存 miss: %s -> %s", host, self._decision_cache[host])

        return self._decision_cache[host]

    def decide_ip(self, ip_text: str) -> Decision:
        """按 IP 字面值决策，供透明劫持模式使用（无 DNS、无域名规则）。

        Args:
            ip_text (str): 目标 IP 字符串。

        Returns:
            Decision: 私网或中国段直连，否则走代理。
        """

        if _is_private_literal(ip_text):
            return "direct"

        address = ipaddress.ip_address(ip_text)
        if _in_cn(
            int(address), address.max_prefixlen, self._rules.cn_v4, self._rules.cn_v6
        ):
            return "direct"

        return "proxy"

    async def _decide_host(self, host: str) -> Decision:
        """镜像 PAC `FindProxyForURL` 的分支顺序做路由决策。"""

        rules = self._rules

        if _match_suffix(host, rules.direct_domains, rules.direct_groups):
            return "direct"
        if _match_suffix(host, rules.proxy_domains, rules.proxy_groups):
            return "proxy"

        # 先做 IP 决策，避免 IPv6 被 isPlainHostName 误判或触发 DNS。
        try:
            ipaddress.ip_address(host)
        except ValueError:
            pass
        else:
            return self.decide_ip(host)

        if "." not in host or host == "localhost":
            return "direct"  # PAC: isPlainHostName

        if host[host.rfind(".") :] in rules.local_tlds:
            return "direct"  # PAC: local TLD

        if _is_private_literal(host):
            return "direct"  # PAC: isPrivateIp

        try:
            address_infos = await asyncio.get_running_loop().getaddrinfo(
                host, None, proto=socket.IPPROTO_TCP
            )
        except OSError:
            logger.debug("DNS 解析失败 %s，兜底走代理", host)
            return "proxy"  # PAC: dnsResolve 失败也走代理

        # 与 PAC dnsResolve 一致：任一解析结果直连即直连。
        if any(self.decide_ip(str(item[4][0])) == "direct" for item in address_infos):
            return "direct"

        return "proxy"


async def _pipe(
    source: asyncio.StreamReader, destination: asyncio.StreamWriter
) -> None:
    """把 source 的字节流单向复制到 destination，供隧道双向转发使用。"""

    try:
        while chunk := await source.read(65536):
            destination.write(chunk)
            await destination.drain()
    except (ConnectionError, OSError):
        pass
    finally:
        destination.close()


async def _write_http_error(writer: asyncio.StreamWriter, status: str) -> None:
    """向客户端写入简短的 HTTP 错误响应。"""

    writer.write(f"HTTP/1.1 {status}\r\n\r\n".encode())
    await writer.drain()


def _strip_hop_headers(rest_headers: bytes) -> bytes:
    """直连场景移除代理专用 hop-by-hop 头，避免污染源站请求。"""

    hop_by_hop = (b"proxy-connection:", b"proxy-authorization:")
    lines = [
        line
        for line in rest_headers.split(b"\r\n")
        if not line.lower().startswith(hop_by_hop)
    ]

    return b"\r\n".join(lines)


def _parse_original_dst(sockaddr: bytes) -> tuple[int, str]:
    """解析 SO_ORIGINAL_DST 返回的 sockaddr_in，得到目标 (端口, IPv4)。

    Args:
        sockaddr (bytes): getsockopt 返回的原始 sockaddr_in 字节流。

    Returns:
        tuple[int, str]: 目标端口与 IPv4 字符串。

    Raises:
        ValueError: 地址族不是 AF_INET（如 IPv6）时抛出。
    """

    family = struct.unpack("=H", sockaddr[:2])[0]
    if family != socket.AF_INET:
        raise ValueError(f"不支持的地址族 {family}")

    port = struct.unpack("!H", sockaddr[2:4])[0]
    ip_text = socket.inet_ntoa(sockaddr[4:8])

    return port, ip_text


async def _connect_target(
    config: ProxyConfig,
    host: str,
    port: int,
    decision: Decision,
) -> tuple[asyncio.StreamReader, asyncio.StreamWriter] | None:
    """按决策建立上游连接；直连失败或上游不可达时记录日志并返回 None。

    Args:
        config (ProxyConfig): 代理运行参数。
        host (str): 目标主机名。
        port (int): 目标端口。
        decision (Decision): 路由决策，`direct` 直连目标，否则走上游代理。

    Returns:
        tuple[StreamReader, StreamWriter] | None: 连接读写对；失败时 None。
    """

    if decision == "direct":
        try:
            return await asyncio.open_connection(host, port)
        except OSError as exc:
            logger.warning("直连失败 %s: %s", _format_authority(host, port), exc)
            return None

    upstream = _format_authority(config.upstream_host, config.upstream_port)
    try:
        return await asyncio.open_connection(config.upstream_host, config.upstream_port)
    except OSError as exc:
        logger.warning("上游代理不可达 %s: %s", upstream, exc)
        return None


async def _request_upstream_tunnel(
    upstream_reader: asyncio.StreamReader,
    upstream_writer: asyncio.StreamWriter,
    host: str,
    port: int,
) -> bool:
    """向上游代理发送 CONNECT 并等待 2xx 响应。

    Args:
        upstream_reader (StreamReader): 上游连接读端。
        upstream_writer (StreamWriter): 上游连接写端。
        host (str): 隧道目标主机名。
        port (int): 隧道目标端口。

    Returns:
        bool: 上游确认建立隧道时 True，否则 False。
    """

    authority = _format_authority(host, port)
    connect_line = f"CONNECT {authority} HTTP/1.1\r\nHost: {authority}\r\n\r\n"
    upstream_writer.write(connect_line.encode())
    await upstream_writer.drain()

    try:
        status_line = await upstream_reader.readuntil(b"\r\n\r\n")
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError):
        logger.warning("上游对 CONNECT %s 未返回状态行", authority)
        return False

    parts = status_line.split(b" ", 2)
    if len(parts) < 2:
        logger.warning("上游对 CONNECT %s 返回了非法状态行", authority)
        return False

    status = parts[1]
    if not status.startswith(b"2"):
        logger.warning(
            "上游拒绝 CONNECT %s, status=%s",
            authority,
            status.decode(errors="replace"),
        )
        return False

    return True


async def _tunnel(
    store: RuleStore,
    config: ProxyConfig,
    client_reader: asyncio.StreamReader,
    client_writer: asyncio.StreamWriter,
    host: str,
    port: int,
) -> None:
    """处理 CONNECT 请求：决策后建立上游隧道并双向转发。"""

    decision = await store.decide(host)
    logger.info("CONNECT %s -> %s", _format_authority(host, port), decision)

    upstream = await _connect_target(config, host, port, decision)
    if upstream is None:
        await _write_http_error(client_writer, "502 Bad Gateway")
        return
    upstream_reader, upstream_writer = upstream

    if decision != "direct":
        tunnel_ready = await _request_upstream_tunnel(
            upstream_reader, upstream_writer, host, port
        )
        if not tunnel_ready:
            await _write_http_error(client_writer, "502 Bad Gateway")
            upstream_writer.close()
            return

    client_writer.write(b"HTTP/1.1 200 Connection Established\r\n\r\n")
    await client_writer.drain()

    await asyncio.gather(
        _pipe(client_reader, upstream_writer),
        _pipe(upstream_reader, client_writer),
        return_exceptions=True,
    )


async def _handle_http(
    store: RuleStore,
    config: ProxyConfig,
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
    header: bytes,
) -> None:
    """处理普通 HTTP 请求：决策后直连或原样转发给上游代理。"""

    request_line, rest_headers = header.split(b"\r\n", 1)
    method, url, version = request_line.decode(errors="replace").split(" ", 2)
    parsed = urlsplit(url)

    if parsed.hostname is None:
        await _write_http_error(writer, "400 Bad Request")
        return

    host, port = parsed.hostname, parsed.port or (
        443 if parsed.scheme == "https" else 80
    )

    decision = await store.decide(host)

    # 本机 HTTP 请求量很大；默认只记外部请求，--verbose 才把本机请求展开到 DEBUG。
    if host.lower() in {"127.0.0.1", "localhost", "::1"}:
        logger.debug("HTTP %s %s -> %s", method, url, decision)
    else:
        logger.info("HTTP %s %s -> %s", method, url, decision)

    upstream = await _connect_target(config, host, port, decision)
    if upstream is None:
        await _write_http_error(writer, "502 Bad Gateway")
        return

    upstream_reader, upstream_writer = upstream

    if decision == "direct":
        path = (parsed.path or "/") + (("?" + parsed.query) if parsed.query else "")
        kept = [
            line
            for line in _strip_hop_headers(rest_headers).rstrip(b"\r\n").split(b"\r\n")
            if line
        ]

        # 这里只改写首个请求行；若浏览器在 keep-alive 连接上复用，后续请求仍是
        # 绝对 URL，源站可能返回 404。因此直连时要求源站回完即关；Upgrade 握手除外。
        if not any(line.lower().startswith(b"upgrade:") for line in kept):
            kept = [
                line for line in kept if not line.lower().startswith(b"connection:")
            ]
            kept.append(b"Connection: close")

        outgoing = (
            f"{method} {path} {version}\r\n".encode() + b"\r\n".join(kept) + b"\r\n\r\n"
        )
    else:
        # 上游代理接收绝对 URL，保持原始请求头即可。
        outgoing = header

    upstream_writer.write(outgoing)
    await upstream_writer.drain()

    await asyncio.gather(
        _pipe(reader, upstream_writer),
        _pipe(upstream_reader, writer),
        return_exceptions=True,
    )


async def _handle_transparent(
    store: RuleStore,
    config: ProxyConfig,
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
) -> None:
    """处理透明劫持连接：读 SO_ORIGINAL_DST 拿真实目标，按 IP 决策后转发。

    客户端感知不到代理存在，因此不返回任何 HTTP 状态；失败路径统一关闭
    客户端连接（RST），让应用快速感知失败重试，等价 HTTP 模式的 502。
    """

    store.refresh()

    try:
        sock = writer.get_extra_info("socket")
        if sock is None:
            logger.debug("透明连接拿不到底层 socket")
            return

        try:
            port, ip_text = _parse_original_dst(
                sock.getsockopt(socket.SOL_IP, SO_ORIGINAL_DST, 16)
            )
        except (OSError, ValueError) as exc:
            logger.debug("读取 SO_ORIGINAL_DST 失败: %s", exc)
            return

        # 目标为自身监听端口时丢弃，避免 REDIRECT 自循环。
        if ip_text.startswith("127.") and port == config.listen_port:
            logger.debug("透明连接目标为本机监听端口，丢弃: %s", ip_text)
            return

        decision = store.decide_ip(ip_text)
        logger.info("透明 %s -> %s", _format_authority(ip_text, port), decision)

        upstream = await _connect_target(config, ip_text, port, decision)
        if upstream is None:
            return

        upstream_reader, upstream_writer = upstream

        if decision != "direct":
            tunnel_ready = await _request_upstream_tunnel(
                upstream_reader, upstream_writer, ip_text, port
            )
            if not tunnel_ready:
                upstream_writer.close()
                return

        await asyncio.gather(
            _pipe(reader, upstream_writer),
            _pipe(upstream_reader, writer),
            return_exceptions=True,
        )
    finally:
        writer.close()


async def _handle_connection(
    store: RuleStore,
    config: ProxyConfig,
    reader: asyncio.StreamReader,
    writer: asyncio.StreamWriter,
) -> None:
    """代理入口：按 CONNECT / 普通 HTTP 分发请求。"""

    try:
        store.refresh()
        header = await reader.readuntil(b"\r\n\r\n")

        first_line = header.split(b"\r\n", 1)[0].decode(errors="replace")
        method, target, _version = first_line.split(" ", 2)

        if method == "CONNECT":
            host, port = _split_authority(target)
            await _tunnel(store, config, reader, writer, host, port)
        else:
            await _handle_http(store, config, reader, writer, header)
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, ValueError):
        logger.debug("请求头不完整或非法, 关闭连接")
    except OSError as exc:
        logger.debug("连接读写异常: %s", exc)
    finally:
        writer.close()


async def _serve(store: RuleStore, config: ProxyConfig) -> None:
    """启动代理服务并保持运行。"""

    # 透明劫持仅 IPv4：REDIRECT 落点是 127.0.0.1:<port>。
    listen_hosts = config.listen_hosts
    if config.transparent:
        normalized: list[str] = []
        skipped: list[str] = []
        for host in listen_hosts:
            ipv4_host = _transparent_listen_host(host)
            if ipv4_host is None:
                skipped.append(host)
            elif ipv4_host not in normalized:
                normalized.append(ipv4_host)
        listen_hosts = tuple(normalized)
        if skipped:
            logger.debug("透明模式忽略非 IPv4 监听地址: %s", ", ".join(skipped))

    if not listen_hosts:
        raise ValueError("没有可用的监听地址")

    upstream_authority = _format_authority(config.upstream_host, config.upstream_port)
    handler = (
        functools.partial(_handle_transparent, store, config)
        if config.transparent
        else functools.partial(_handle_connection, store, config)
    )

    servers: list[tuple[str, asyncio.Server]] = []
    failures: list[tuple[str, OSError]] = []
    for host in listen_hosts:
        try:
            server = await asyncio.start_server(handler, host, config.listen_port)
        except OSError as exc:
            failures.append((host, exc))
            continue
        servers.append((host, server))

    if not servers:
        host, exc = failures[0]
        logger.error(
            "监听失败 %s: %s", _format_authority(host, config.listen_port), exc
        )
        raise exc

    for host, exc in failures:
        logger.warning(
            "跳过监听 %s: %s", _format_authority(host, config.listen_port), exc
        )

    listen_authorities = ", ".join(
        _format_authority(host, config.listen_port) for host, _ in servers
    )
    mode = "透明劫持" if config.transparent else "HTTP"
    logger.info(
        "pacproxy(%s) 监听 %s，直连 / 转发 %s",
        mode,
        listen_authorities,
        upstream_authority,
    )

    if not config.transparent:
        logger.info(
            "export HTTPS_PROXY=http://%s NO_PROXY=localhost,127.0.0.1,::1",
            _format_authority(servers[0][0], config.listen_port),
        )

    try:
        await asyncio.gather(*(server.serve_forever() for _, server in servers))
    finally:
        for _, server in servers:
            server.close()
        await asyncio.gather(
            *(server.wait_closed() for _, server in servers),
            return_exceptions=True,
        )


def _parse_args() -> argparse.Namespace:
    """解析 CLI 参数，全部有默认值。"""

    parser = argparse.ArgumentParser(
        description="复现 gfw-pac 路由逻辑的本地转发代理（HTTP / 透明劫持）"
    )
    parser.add_argument(
        "--rules-dir",
        type=Path,
        default=DEFAULT_RULES_DIR,
        help=f"渲染合并后的规则目录（默认 {DEFAULT_RULES_DIR}）",
    )
    parser.add_argument(
        "--listen-host",
        type=_parse_listen_hosts,
        default=DEFAULT_LISTEN_HOSTS,
        dest="listen_hosts",
        help="监听地址，逗号分隔（默认 127.0.0.1,::1；透明模式仅 IPv4）",
    )
    parser.add_argument(
        "--listen",
        type=int,
        default=DEFAULT_LISTEN_PORT,
        help=f"监听端口（默认 {DEFAULT_LISTEN_PORT}）",
    )
    parser.add_argument(
        "--upstream",
        default=DEFAULT_UPSTREAM,
        help=f"上游 HTTP 代理 host:port 或 [IPv6]:port（默认 {DEFAULT_UPSTREAM}）",
    )
    parser.add_argument(
        "--transparent",
        action="store_true",
        help="透明劫持模式：读 SO_ORIGINAL_DST 决策并转发（仅支持 IPv4 监听）",
    )
    parser.add_argument(
        "-v", "--verbose", action="store_true", help="输出 DEBUG 级别日志"
    )
    parser.add_argument(
        "--log", type=Path, default=None, help="日志文件路径（默认 stderr）"
    )
    parser.add_argument(
        "--override-dir",
        type=Path,
        default=None,
        help="用户自定义规则叠加目录（可选；同名文件与主规则合并读取）",
    )

    return parser.parse_args()


def _build_config(args: argparse.Namespace) -> ProxyConfig:
    """把 CLI 参数组装成 `ProxyConfig`。"""

    upstream_host, upstream_port = _split_authority(
        args.upstream, default_port=DEFAULT_UPSTREAM_PORT
    )

    return ProxyConfig(
        listen_hosts=args.listen_hosts,
        listen_port=args.listen,
        upstream_host=upstream_host,
        upstream_port=upstream_port,
        rules_dir=args.rules_dir,
        override_dir=args.override_dir,
        transparent=args.transparent,
        verbose=args.verbose,
        log_path=args.log,
    )


def main() -> None:
    """CLI 入口：启动代理服务。"""

    args = _parse_args()
    config = _build_config(args)
    _setup_logging(config.verbose, config.log_path)
    store = RuleStore(config.rule_files)

    try:
        asyncio.run(_serve(store, config))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
