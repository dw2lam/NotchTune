// Public IOKit HID headers that IOKit's own Swift module leaves out: reading
// and writing the properties of one keyboard or mouse.
#include <IOKit/hid/IOHIDUsageTables.h>
#include <IOKit/hid/IOHIDManager.h>
#include <IOKit/hidsystem/IOHIDEventSystemClient.h>
#include <IOKit/hidsystem/IOHIDServiceClient.h>
