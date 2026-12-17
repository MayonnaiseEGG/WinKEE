# frozen_string_literal: true

#
# WinKEE - a two VM Windows kernel debugging lab.
#
#   debugger  WinDbg + symbols, attaches to the debuggee kernel
#   debuggee  the target, boots with kernel debugging enabled
#
# All machine specific values come from config/lab.json so that the PowerShell
# tooling and Vagrant agree on IPs, the KDNET key and the serial pipe path.
#

require "json"

ROOT = File.expand_path(__dir__)
CONFIG_FILE = File.join(ROOT, "config", "lab.json")

unless File.exist?(CONFIG_FILE)
  raise <<~MSG
    config/lab.json is missing. Run `.\lab.ps1 init` once: it copies
    config/lab.example.json and generates the KDNET key the debuggee needs.
  MSG
end

LAB = JSON.parse(File.read(CONFIG_FILE))
HOST_CFG = LAB.fetch("host")
DEBUGGER_CFG = LAB.fetch("debugger")
DEBUGGEE_CFG = LAB.fetch("debuggee")

TRANSPORT = ENV.fetch("WINKE_TRANSPORT", HOST_CFG.fetch("transport", "net")).to_s.downcase
unless %w[net serial].include?(TRANSPORT)
  raise "WINKE_TRANSPORT must be 'net' or 'serial', got '#{TRANSPORT}'"
end

KD_KEY = DEBUGGEE_CFG.fetch("kdnetKey", "").to_s.strip
if TRANSPORT == "net" && KD_KEY.empty?
  raise "debuggee.kdnetKey is empty in config/lab.json - run `lab.ps1 init` to generate one."
end

KD_PORT = DEBUGGEE_CFG.fetch("kdnetPort", 50_000).to_i
HEADLESS = ENV.fetch("WINKE_HEADLESS", "0") == "1"

# VirtualBox exposes a serial port over a named pipe on Windows and a UNIX domain
# socket everywhere else, so the two guests need different defaults per host.
WINDOWS_HOST = !!(RbConfig::CONFIG["host_os"] =~ /mswin|mingw|cygwin/i)

SERIAL_MODE = DEBUGGEE_CFG.fetch("serialMode", "pipe").to_s.downcase
unless %w[pipe tcp].include?(SERIAL_MODE)
  raise "debuggee.serialMode must be 'pipe' or 'tcp', got '#{SERIAL_MODE}'"
end

SERIAL_PIPE = begin
  configured = DEBUGGEE_CFG.fetch("serialPipe", "").to_s
  if configured.empty?
    WINDOWS_HOST ? '\\\\.\\pipe\\winkee-kd' : "/tmp/winkee-kd"
  else
    configured
  end
end

SERIAL_TCP_PORT = DEBUGGEE_CFG.fetch("kdSerialPort", 55_555).to_i

# The debuggee is the pipe server, the debugger the client: the server end has to
# exist first, which is why the target is started before WinDbg connects.
def serial_args(uart, side)
  if SERIAL_MODE == "tcp"
    if side == :server
      ["--uartmode#{uart}", "tcpserver", SERIAL_TCP_PORT.to_s]
    else
      ["--uartmode#{uart}", "tcpclient", "127.0.0.1:#{SERIAL_TCP_PORT}"]
    end
  elsif side == :server
    ["--uartmode#{uart}", "server", SERIAL_PIPE]
  else
    ["--uartmode#{uart}", "client", SERIAL_PIPE]
  end
end

Vagrant.configure("2") do |config|
  config.vm.box = HOST_CFG.fetch("boxName")
  config.vm.box_check_update = false
  config.vm.guest = :windows
  config.vm.communicator = "winrm"
  config.vm.boot_timeout = HOST_CFG.fetch("bootTimeout", 1500).to_i
  config.vm.graceful_halt_timeout = 180

  config.vm.synced_folder ".", "/vagrant", disabled: true

  config.winrm.username = HOST_CFG.fetch("winrmUser", "vagrant")
  config.winrm.password = HOST_CFG.fetch("winrmPassword", "vagrant")
  config.winrm.transport = :plaintext
  config.winrm.basic_auth_only = true
  config.winrm.timeout = 3600
  config.winrm.retry_limit = 60
  config.winrm.retry_delay = 10

  config.vm.provider "virtualbox" do |vb|
    vb.gui = !HEADLESS
    vb.linked_clone = true
  end

  config.vm.define "debugger", primary: true do |machine|
    machine.vm.hostname = DEBUGGER_CFG.fetch("hostname", "DEBUGGER")
    machine.vm.network "private_network", ip: DEBUGGER_CFG.fetch("ip")

    machine.vm.provider "virtualbox" do |vb|
      vb.name = "winkee-debugger"
      vb.memory = DEBUGGER_CFG.fetch("memory", 6144).to_i
      vb.cpus = DEBUGGER_CFG.fetch("cpus", 4).to_i
      vb.customize ["modifyvm", :id, "--vram", "64"]
      vb.customize ["modifyvm", :id, "--graphicscontroller", "vboxsvga"]
      vb.customize ["modifyvm", :id, "--clipboard", "bidirectional"]
      vb.customize ["modifyvm", :id, "--natdnshostresolver1", "on"]

      if TRANSPORT == "serial"
        vb.customize ["modifyvm", :id, "--uart2", "0x2F8", "3"]
        vb.customize(["modifyvm", :id] + serial_args(2, :client))
      end
    end

    machine.vm.provision "common", type: "powershell", path: "provision/common.ps1",
      args: ["-Role", "debugger"]

    machine.vm.provision "debugger", type: "powershell", path: "provision/debugger.ps1",
      args: [
        "-Role", "debugger",
        "-Transport", TRANSPORT,
        "-DebuggeeIp", DEBUGGEE_CFG.fetch("ip"),
        "-KdPort", KD_PORT.to_s,
        "-KdKey", KD_KEY,
        "-HevdVersion", DEBUGGEE_CFG.fetch("hevdVersion", "latest").to_s
      ]
  end

  config.vm.define "debuggee" do |machine|
    machine.vm.hostname = DEBUGGEE_CFG.fetch("hostname", "DEBUGGEE")
    machine.vm.network "private_network", ip: DEBUGGEE_CFG.fetch("ip")

    machine.vm.provider "virtualbox" do |vb|
      vb.name = "winkee-debuggee"
      vb.memory = DEBUGGEE_CFG.fetch("memory", 4096).to_i
      vb.cpus = DEBUGGEE_CFG.fetch("cpus", 2).to_i
      vb.customize ["modifyvm", :id, "--vram", "32"]
      vb.customize ["modifyvm", :id, "--graphicscontroller", "vboxsvga"]
      vb.customize ["modifyvm", :id, "--natdnshostresolver1", "on"]

      if TRANSPORT == "serial"
        vb.customize ["modifyvm", :id, "--uart1", "0x3F8", "4"]
        vb.customize(["modifyvm", :id] + serial_args(1, :server))
      end
    end

    machine.vm.provision "common", type: "powershell", path: "provision/common.ps1",
      args: ["-Role", "debuggee"]

    machine.vm.provision "debuggee", type: "powershell", path: "provision/debuggee.ps1",
      args: [
        "-Role", "debuggee",
        "-Transport", TRANSPORT,
        "-DebuggerIp", DEBUGGER_CFG.fetch("ip"),
        "-KdPort", KD_PORT.to_s,
        "-KdKey", KD_KEY,
        "-HevdVersion", DEBUGGEE_CFG.fetch("hevdVersion", "latest").to_s
      ]
  end
end
