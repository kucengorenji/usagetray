#!/usr/bin/perl
# Runs UsageTray's media-clients streamer inside /usr/bin/perl, which macOS
# entitles to read MediaRemote. The argument is the streamer's binary.
use strict;
use warnings;
use DynaLoader;

my $binary = shift or die "usage: usagetray-media-clients.pl BINARY\n";
my $handle = DynaLoader::dl_load_file($binary, 0)
  or die "Failed to load $binary: " . DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($handle, "dropsini_media_clients_stream")
  or die "Symbol not found in $binary\n";
DynaLoader::dl_install_xsub("main::stream", $symbol);
stream();
