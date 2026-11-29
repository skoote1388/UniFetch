#!/usr/bin/env perl
use strict;
use warnings;
use File::Basename qw(basename);
use Getopt::Long qw(GetOptions);
use JSON::PP ();
use Sys::Hostname qw(hostname);

our $VERSION = '0.2.0';

my %LOGOS = (
    arch => [
        "       /\\",
        "      /  \\",
        "     /\\   \\",
        "    /      \\",
        "   /   ,,   \\",
        "  /   |  |  -\\",
        " /_-''    ''-_\\",
    ],
    ubuntu => [
        "         _",
        "     ---(_)",
        " _/  ---  \\",
        "(_) |   |",
        "  \\  --- _/",
        "     ---(_)",
    ],
    debian => [
        "       _____",
        "      /  __ \\",
        "     |  /    |",
        "     |  \\___-",
        "      -_",
        "        --_",
    ],
    fedora => [
        "      _____",
        "     / ____|",
        "    | |  __",
        "    | | |_ |",
        "    | |__| |",
        "     \\_____/",
    ],
    macos => [
        "       .:.",
        "      .:::.",
        "     .:::::.",
        "    .:::::::.",
        "   .:::::::::.",
        "      |   |",
    ],
    freebsd => [
        "       ____",
        "     .'    '.",
        "    /  .--.  \\",
        "   |  /    \\  |",
        "   |  \\    /  |",
        "    \\  '--'  /",
        "     '.____.'",
    ],
    generic => [
        "       .--.",
        "      |o_o |",
        "      |:_/ |",
        "     //   \\ \\",
        "    (|     | )",
        "   /'\\_   _/`\\",
        "   \\___)=(___/",
    ],
);

my %ANSI = (
    reset   => "\e[0m",
    bold    => "\e[1m",
    cyan    => "\e[36m",
    blue    => "\e[34m",
    green   => "\e[32m",
    yellow  => "\e[33m",
    magenta => "\e[35m",
);

sub run {
    my ($command, $timeout) = @_;
    $timeout = 2 unless defined $timeout;
    return '' unless ref($command) eq 'ARRAY' && @$command && length $command->[0];

    my $pid = open(my $fh, '-|');
    return '' unless defined $pid;
    if ($pid == 0) {
        open(STDERR, '>', '/dev/null') or exit 1;
        exec { $command->[0] } @$command;
        exit 1;
    }

    my $output = '';
    my $failed = 0;
    eval {
        local $SIG{ALRM} = sub { die "timeout\n" };
        alarm($timeout);
        while (defined(my $line = <$fh>)) {
            $output .= $line;
        }
        alarm(0);
        1;
    } or do {
        alarm(0);
        kill 'KILL', $pid;
        $failed = 1;
    };
    my $closed = close($fh);
    return '' if $failed || !$closed;

    $output =~ s/\A\s+|\s+\z//g;
    return $output;
}

sub read_text {
    my ($path) = @_;
    open(my $fh, '<', $path) or return '';
    local $/;
    my $content = <$fh>;
    close($fh);
    return '' unless defined $content;
    $content =~ s/\A\s+|\s+\z//g;
    return $content;
}

sub system_name {
    my $name = run(['uname', '-s']);
    return $name if length $name;
    my %fallback = (
        linux     => 'Linux',
        darwin    => 'Darwin',
        freebsd   => 'FreeBSD',
        openbsd   => 'OpenBSD',
        netbsd    => 'NetBSD',
        dragonfly => 'DragonFly',
    );
    return $fallback{$^O} // ucfirst($^O);
}

sub system_release {
    return run(['uname', '-r']);
}

sub machine {
    return run(['uname', '-m']);
}

sub detect_os {
    my $system = system_name();
    if ($system eq 'Linux') {
        my %data;
        for my $line (split /\n/, read_text('/etc/os-release')) {
            next unless $line =~ /\A([^=]+)=(.*)\z/s;
            my ($key, $value) = ($1, $2);
            $value =~ s/\A\s+|\s+\z//g;
            $value =~ s/\A"+|"+\z//g;
            $data{$key} = $value;
        }
        my $name = $data{PRETTY_NAME} || $data{NAME} || 'Linux';
        my $ident = lc($data{ID} || 'linux');
        return ($name, $ident);
    }
    if ($system eq 'Darwin') {
        my $version = run(['sw_vers', '-productVersion']);
        return ($version ? "macOS $version" : 'macOS', 'macos');
    }
    if ($system =~ /\A(?:FreeBSD|OpenBSD|NetBSD|DragonFly)\z/) {
        return ("$system " . system_release(), lc($system));
    }
    my $release = system_release();
    my $name = length($release) ? "$system $release" : $system;
    return ($name, lc($system));
}

sub detect_cpu {
    my $system = system_name();
    if ($system eq 'Linux') {
        for my $line (split /\n/, read_text('/proc/cpuinfo')) {
            return $1 if $line =~ /\A\s*(?:model name|hardware)\s*:\s*(.+)\z/i;
        }
    }
    if ($system eq 'Darwin') {
        for my $key (qw(machdep.cpu.brand_string hw.model)) {
            my $value = run(['sysctl', '-n', $key]);
            return $value if length $value;
        }
    }
    for my $key (qw(hw.model hw.machine)) {
        my $value = run(['sysctl', '-n', $key]);
        return $value if length($value) && $value !~ /\A(?:x86_64|amd64|arm64)\z/i;
    }
    my $processor = run(['uname', '-p']);
    return $processor if length($processor) && $processor !~ /\Aunknown\z/i;
    my $arch = machine();
    return length($arch) ? $arch : 'Unknown';
}

sub detect_gpu {
    my $value = run(['nvidia-smi', '--query-gpu=name', '--format=csv,noheader']);
    if (length $value) {
        my ($first) = split /\n/, $value;
        $first =~ s/\A\s+|\s+\z//g;
        return $first;
    }

    my $system = system_name();
    if ($system eq 'Linux') {
        for my $line (split /\n/, run(['lspci'])) {
            next unless $line =~ /VGA compatible controller|3D controller|Display controller/i;
            return $1 if $line =~ /:\s*(.+)\z/;
        }
    }
    if ($system eq 'Darwin') {
        for my $line (split /\n/, run(['system_profiler', 'SPDisplaysDataType'], 5)) {
            return $1 if $line =~ /Chipset Model:\s*(.+)\z/;
        }
    }
    return '';
}

sub format_bytes {
    my ($value) = @_;
    my $amount = 0 + $value;
    for my $unit (qw(B KiB MiB GiB TiB)) {
        if ($amount < 1024 || $unit eq 'TiB') {
            return $unit eq 'B' ? sprintf('%d B', int($amount)) : sprintf('%.1f %s', $amount, $unit);
        }
        $amount /= 1024;
    }
    return sprintf('%.1f TiB', $amount);
}

sub memory_info {
    my $system = system_name();
    if ($system eq 'Linux') {
        my ($total, $available);
        for my $line (split /\n/, read_text('/proc/meminfo')) {
            next unless $line =~ /\A(MemTotal|MemAvailable):\s+(\d+)/;
            my $bytes = $2 * 1024;
            $total = $bytes if $1 eq 'MemTotal';
            $available = $bytes if $1 eq 'MemAvailable';
        }
        if (defined $total && defined $available) {
            my $used = $total - $available;
            return format_bytes($used) . ' / ' . format_bytes($total);
        }
    } elsif ($system eq 'Darwin') {
        my $total_text = run(['sysctl', '-n', 'hw.memsize']);
        my $vm = run(['vm_stat']);
        if ($total_text =~ /\A\d+\z/) {
            my $total = 0 + $total_text;
            my $page_size = $vm =~ /page size of (\d+) bytes/ ? $1 : 4096;
            my %pages;
            for my $line (split /\n/, $vm) {
                $pages{$1} = int(0 + $2) if $line =~ /\A\s*([^:]+?)\s*:\s+([\d.]+)/;
            }
            my $free = exists $pages{'Pages free'} ? $pages{'Pages free'} : 0;
            my $inactive = exists $pages{'Pages inactive'} ? $pages{'Pages inactive'} : 0;
            my $used = $total - ($free + $inactive) * $page_size;
            $used = 0 if $used < 0;
            return format_bytes($used) . ' / ' . format_bytes($total);
        }
    } else {
        my $total_text = run(['sysctl', '-n', 'hw.physmem']);
        $total_text = run(['sysctl', '-n', 'hw.physmem64']) unless length $total_text;
        return format_bytes($total_text) . ' total' if $total_text =~ /\A\d+\z/;
    }
    return '';
}

sub detect_uptime {
    my $seconds;
    if (system_name() eq 'Linux') {
        my @raw = split /\s+/, read_text('/proc/uptime');
        return '' unless @raw && $raw[0] =~ /\A\d/;
        $seconds = int($raw[0]);
    } else {
        my $boot = run(['sysctl', '-n', 'kern.boottime']);
        return '' unless $boot =~ /sec\s*=\s*(\d+)/;
        my $boot_seconds = $1;
        my $delta = time() - $boot_seconds;
        $seconds = $delta > 0 ? $delta : 0;
    }

    my $days = int($seconds / 86400);
    my $remainder = $seconds % 86400;
    my $hours = int($remainder / 3600);
    my $minutes = int(($remainder % 3600) / 60);
    my @parts;
    push @parts, "${days}d" if $days;
    push @parts, "${hours}h" if $hours;
    push @parts, "${minutes}m";
    return join ' ', @parts;
}

sub detect_desktop {
    my $desktop = $ENV{XDG_CURRENT_DESKTOP} || $ENV{DESKTOP_SESSION} || '';
    if (length $desktop) {
        $desktop =~ s/:/ \/ /g;
        return $desktop;
    }
    return 'KDE Plasma' if $ENV{KDE_FULL_SESSION};
    return 'MATE' if $ENV{MATE_DESKTOP_SESSION_ID};
    return 'GNOME' if $ENV{GNOME_DESKTOP_SESSION_ID};
    return '';
}

sub detect_window_manager {
    return 'Wayland' if $ENV{WAYLAND_DISPLAY};
    if ($ENV{DISPLAY}) {
        my $value = run(['xprop', '-root', '_NET_SUPPORTING_WM_CHECK']);
        if ($value =~ /window id # (0x[0-9a-fA-F]+)/) {
            my $window_id = $1;
            my $name = run(['xprop', '-id', $window_id, '_NET_WM_NAME']);
            return $1 if $name =~ /=\s*"([^"]+)"/;
        }
        return 'X11';
    }
    return '';
}

sub detect_packages {
    my ($os_id) = @_;
    my %commands = (
        arch        => ['pacman', '-Qq'],
        endeavouros => ['pacman', '-Qq'],
        cachyos     => ['pacman', '-Qq'],
        manjaro     => ['pacman', '-Qq'],
        debian      => ['dpkg-query', '-f', '.\\n', '-W'],
        ubuntu      => ['dpkg-query', '-f', '.\\n', '-W'],
        linuxmint   => ['dpkg-query', '-f', '.\\n', '-W'],
        fedora      => ['rpm', '-qa'],
        opensuse    => ['rpm', '-qa'],
        alpine      => ['apk', 'info'],
        void        => ['xbps-query', '-l'],
        freebsd     => ['pkg', 'info'],
        openbsd     => ['pkg_info'],
        netbsd      => ['pkg_info'],
    );

    my @candidates = defined($os_id) && $commands{$os_id} ? ($commands{$os_id}) : ();
    if (!@candidates && system_name() eq 'Linux') {
        @candidates = (
            ['pacman', '-Qq'],
            ['dpkg-query', '-f', '.\\n', '-W'],
            ['rpm', '-qa'],
            ['apk', 'info'],
            ['xbps-query', '-l'],
        );
    }
    for my $command (@candidates) {
        my $output = run($command, 5);
        next unless length $output;
        my @lines = split /\n/, $output;
        my $count = scalar @lines;
        return "$count";
    }
    return '';
}

sub detect_disk {
    for my $line (split /\n/, run(['df', '-Pk', '/'])) {
        my @fields = split /\s+/, $line;
        next unless @fields >= 5 && $fields[4] =~ /%\z/ && $fields[1] =~ /\A\d+\z/ && $fields[3] =~ /\A\d+\z/;
        my $used = $fields[2] * 1024;
        return format_bytes($used) . ' / ' . format_bytes($fields[1] * 1024);
    }
    return '';
}

sub detect_terminal {
    return $ENV{TERM_PROGRAM} if $ENV{TERM_PROGRAM};
    return $ENV{TERM} if $ENV{TERM} && $ENV{TERM} ne 'dumb';
    return '';
}

sub detect_logo {
    my ($os_id) = @_;
    my %groups = (
        arch    => { map { $_ => 1 } qw(arch endeavouros cachyos manjaro) },
        ubuntu  => { map { $_ => 1 } qw(ubuntu linuxmint pop elementary) },
        debian  => { map { $_ => 1 } qw(debian) },
        fedora  => { map { $_ => 1 } qw(fedora rhel centos) },
        macos   => { map { $_ => 1 } qw(macos) },
        freebsd => { map { $_ => 1 } qw(freebsd openbsd netbsd dragonfly) },
    );
    for my $key (qw(arch ubuntu debian fedora macos freebsd)) {
        return $LOGOS{$key} if defined($os_id) && $groups{$key}{$os_id};
    }
    return $LOGOS{generic};
}

sub collect {
    my ($os_name, $os_id) = detect_os();
    my $user = eval { (getpwuid($<))[0] } || $ENV{USER} || $ENV{LOGNAME} || "uid$<";
    my $host = eval { hostname() } || 'unknown';
    my $system = system_name();
    my $release = system_release();
    my $arch = machine();
    my $perl_version = "$^V";
    $perl_version =~ s/\Av//;

    my @pairs = (
        ['User', "$user\@$host"],
        ['OS', $os_name],
        ['Host', $arch],
        ['Kernel', "$system $release"],
        ['Uptime', detect_uptime()],
        ['Packages', detect_packages($os_id)],
        ['Shell', $ENV{SHELL} ? basename($ENV{SHELL}) : ''],
        ['Terminal', detect_terminal()],
        ['Desktop', detect_desktop()],
        ['Window Manager', detect_window_manager()],
        ['CPU', detect_cpu()],
        ['GPU', detect_gpu()],
        ['Memory', memory_info()],
        ['Disk (/):', detect_disk()],
        ['Perl', $perl_version],
    );
    @pairs = grep { defined $_->[1] && length $_->[1] } @pairs;
    my %info = map { $_->[0] => $_->[1] } @pairs;
    return (\%info, \@pairs, $os_id, detect_logo($os_id));
}

sub render {
    my ($info, $pairs, $logo, $color) = @_;
    my %colors = $color ? %ANSI : map { $_ => '' } keys %ANSI;
    my $title_color = $colors{bold} . $colors{green};
    my $rule = "\xE2\x94\x80" x 28;

    my @lines = (
        $title_color . ($info->{User} // 'UniFetch') . $colors{reset},
        $colors{yellow} . $rule . $colors{reset},
    );
    for my $pair (@$pairs) {
        my ($key, $value) = @$pair;
        next if $key eq 'User';
        push @lines, sprintf('%s%-15s%s %s', $colors{cyan}, $key, $colors{reset}, $value);
    }

    my $width = 0;
    for my $line (@$logo) {
        $width = length($line) if length($line) > $width;
    }

    my $total = @$logo > @lines ? scalar(@$logo) : scalar(@lines);
    my @output;
    for my $index (0 .. $total - 1) {
        my $left = $index < @$logo ? $logo->[$index] : '';
        my $right = $index < @lines ? $lines[$index] : '';
        push @output, sprintf('%s%-*s%s   %s', $colors{blue}, $width, $left, $colors{reset}, $right);
    }
    return join "\n", @output;
}

sub json_object {
    my ($pairs) = @_;
    my $encoder = JSON::PP->new->allow_nonref->utf8;
    return "{\n" . join(",\n", map {
        '  ' . $encoder->encode($_->[0]) . ': ' . $encoder->encode($_->[1])
    } @$pairs) . "\n}";
}

sub usage {
    my ($fh) = @_;
    print {$fh} <<'USAGE';
Usage: unifetch [options]

A lightweight, cross-platform system information tool.

  --no-color   Disable ANSI colors
  --json       Print system information as JSON
  --logo       Print only the detected ASCII logo
  --version    Print the version and exit
  --help       Print this help and exit
USAGE
}

my ($no_color, $as_json, $only_logo, $show_version, $show_help);
GetOptions(
    'no-color' => \$no_color,
    'json'     => \$as_json,
    'logo'     => \$only_logo,
    'version'  => \$show_version,
    'help'     => \$show_help,
) or do {
    usage(*STDERR);
    exit 2;
};

if ($show_version) {
    print "UniFetch $VERSION\n";
    exit 0;
}
if ($show_help) {
    usage(*STDOUT);
    exit 0;
}
if (@ARGV) {
    print STDERR "unifetch: unexpected argument: $ARGV[0]\n";
    usage(*STDERR);
    exit 2;
}

my ($info, $pairs, $os_id, $logo) = collect();
if ($only_logo) {
    print join("\n", @$logo), "\n";
} elsif ($as_json) {
    print json_object($pairs), "\n";
} else {
    my $use_color = !$no_color && -t STDOUT && !exists $ENV{NO_COLOR};
    print render($info, $pairs, $logo, $use_color), "\n";
}
exit 0;
