#ifndef PAIRED_STORE_LOCAL_ADDRESSES_H_
#define PAIRED_STORE_LOCAL_ADDRESSES_H_

#include <flutter_linux/flutter_linux.h>

// Every IPv4 address of this computer, the one of the default route first, as
// `LocalInterfaceAddress` in Dart reads them. Null, with `errno` set, if the
// system can't tell.
FlValue* local_addresses();

#endif  // PAIRED_STORE_LOCAL_ADDRESSES_H_
