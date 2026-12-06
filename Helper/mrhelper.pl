# Runs MRHelper.dylib inside /usr/bin/perl, an Apple-signed binary that
# MediaRemote still serves (macOS 15.4+). Usage: perl mrhelper.pl /abs/path/MRHelper.dylib
use strict;
use DynaLoader;

my $handle = DynaLoader::dl_load_file($ARGV[0], 0)
  or die "Failed to load helper: " . DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "mrhelper_main")
  or die "Symbol mrhelper_main not found\n";
DynaLoader::dl_install_xsub("main::mrhelper_main", $symbol);
mrhelper_main();
