/*
 * Copyright (c) 2024 Huawei Device Co., Ltd.
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

// Reused from HarmonyOS_Samples/sample_in_harmonyos
// (common/src/main/ets/util/NetworkUtil.ets). Only the logger calls were
// adapted to this project's static Logger helper.

import { connection } from '@kit.NetworkKit';
import { Logger } from './Logger';

const TAG: string = '[NetworkUtil]';

export class NetworkUtil {
  /** True when the device currently has a default (Wi-Fi / cellular) network.
   *  Used before a feed fetch so an offline device reports a clear, localised
   *  "no network" error instead of a raw transport failure. */
  public static hasDefaultNet(): boolean {
    try {
      return connection.hasDefaultNetSync();
    } catch (err) {
      Logger.error(`${TAG} checkDefaultNet failed, cause: ${(err as Error).message}`);
      return false;
    }
  }
}
