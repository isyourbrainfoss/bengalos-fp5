/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Print ich/och/mch/cch counts only. Never prints numbers, names or stamps. */
#include "phonebook-calls.h"

#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
	char *path;
	struct fp5_calls calls;
	const struct fp5_call **filtered = NULL;
	size_t n;
	int free_path = 0;

	if (argc >= 2 && argv[1] && argv[1][0]) {
		path = argv[1];
	} else {
		path = fp5_calls_default_db_path();
		free_path = 1;
		if (!path) {
			fprintf(stderr, "pbap-counts: no database path\n");
			return 2;
		}
	}

	fp5_calls_load(path, &calls);
	if (free_path)
		free(path);

	printf("missing=%d readonly=%d total=%zu\n",
	       calls.missing, calls.db_readonly, calls.count);
	n = fp5_calls_filter(&calls, FP5_CALL_FOLDER_ICH, &filtered);
	printf("ich=%zu\n", n);
	free(filtered);
	n = fp5_calls_filter(&calls, FP5_CALL_FOLDER_OCH, &filtered);
	printf("och=%zu\n", n);
	free(filtered);
	n = fp5_calls_filter(&calls, FP5_CALL_FOLDER_MCH, &filtered);
	printf("mch=%zu\n", n);
	free(filtered);
	n = fp5_calls_filter(&calls, FP5_CALL_FOLDER_CCH, &filtered);
	printf("cch=%zu\n", n);
	free(filtered);
	if (calls.errmsg)
		printf("open_error=yes\n");
	fp5_calls_free(&calls);
	return 0;
}
