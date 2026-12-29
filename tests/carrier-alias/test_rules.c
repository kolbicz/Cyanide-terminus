#include <assert.h>
#include <stdio.h>
#include "../../Cyanide/tweaks/carrier_alias_rules.h"

int main(void)
{
    assert(carrier_alias_same_name("Carrier One", "carrierone "));
    assert(!carrier_alias_same_name("Net", "Net A"));
    assert(!carrier_alias_same_name("", "A"));

    const CarrierAliasRule rules[] = { { "Carrier One", "Alpha" }, { "Alpha", "Carrier One" } };
    CarrierAliasNativeRule list[2];
    size_t n = 0;
    const CarrierAliasNativeRule renamed = { "CARRIERONE", "Something", "", false };
    const CarrierAliasNativeRule a = { "Net A", "Carrier One", "", false };
    const CarrierAliasNativeRule again = { "NETA", "Carrier One", "", true };
    const CarrierAliasNativeRule conflict = { "Net A", "Brand", "", false };
    const CarrierAliasNativeRule b = { "Net B", "Brand B", "", false };
    const CarrierAliasNativeRule c = { "Net C", "Brand C", "", false };
#define MERGE(r) carrier_alias_merge_native(rules, 2, list, &n, 2, &(r))
    assert(MERGE(renamed) == CARRIER_ALIAS_MERGE_OK && n == 0);
    assert(MERGE(a) == CARRIER_ALIAS_MERGE_OK && n == 1 && !strcmp(list[0].shown, "Alpha"));
    assert(MERGE(again) == CARRIER_ALIAS_MERGE_OK && n == 1 && list[0].prefix);
    assert(MERGE(conflict) == CARRIER_ALIAS_MERGE_CONFLICT && n == 1);
    assert(MERGE(b) == CARRIER_ALIAS_MERGE_OK && n == 2 && !strcmp(list[1].shown, "Brand B"));
    assert(MERGE(c) == CARRIER_ALIAS_MERGE_FULL && n == 2);
    puts("carrier alias rules: all tests passed");
    return 0;
}
