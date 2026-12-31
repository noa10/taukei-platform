import {expect,it} from "vitest"
import {syntheticBuildDefines} from "../vite.config"

const syntheticEnv={
  TAUKEI_TEST_SYNTHETIC_STAFF:"enabled",
  VITE_TAUKEI_INSTALLATION_ID:"bakaris-synthetic",
  VITE_TAUKEI_STAFF_HOST:"pos.bakaris-synthetic.test",
  VITE_TAUKEI_MANAGER_MODE:"read-only",
}

it("keeps the synthetic staff identity behind an exact test-only build guard",()=>{
  expect(syntheticBuildDefines("build","synthetic-test",syntheticEnv)).toEqual({
    __TAUKEI_TEST_SYNTHETIC_STAFF__:"true",
    __TAUKEI_TEST_SYNTHETIC_SITE__:'"bakaris-synthetic"',
    __TAUKEI_TEST_SYNTHETIC_HOST__:'"pos.bakaris-synthetic.test"',
  })
  for(const [command,mode,env] of [
    ["build","synthetic-test",{...syntheticEnv,TAUKEI_TEST_SYNTHETIC_STAFF:undefined}],
    ["build","synthetic-test",{...syntheticEnv,VITE_TAUKEI_INSTALLATION_ID:"a"}],
    ["build","synthetic-test",{...syntheticEnv,VITE_TAUKEI_STAFF_HOST:"pos.example.org"}],
    ["build","synthetic-test",{...syntheticEnv,VITE_TAUKEI_MANAGER_MODE:"legacy"}],
    ["serve","synthetic-test",syntheticEnv],
    ["build","production",{...syntheticEnv,TAUKEI_TEST_SYNTHETIC_STAFF:undefined}],
    ["build","production",{TAUKEI_TEST_SYNTHETIC_STAFF:"enabled",VITE_TAUKEI_INSTALLATION_ID:"central"}],
    ["build","production",{VITE_TAUKEI_INSTALLATION_ID:"bakaris-synthetic"}],
    ["build","production",{VITE_TAUKEI_STAFF_HOST:"pos.bakaris-synthetic.test"}],
  ] as const)
    expect(()=>syntheticBuildDefines(command,mode,env as NodeJS.ProcessEnv)).toThrow()
  const ordinary=syntheticBuildDefines("build","production",{VITE_TAUKEI_INSTALLATION_ID:"central",VITE_TAUKEI_STAFF_HOST:"pos.example.org"})
  expect(ordinary.__TAUKEI_TEST_SYNTHETIC_STAFF__).toBe("false")
  expect(ordinary.__TAUKEI_TEST_SYNTHETIC_SITE__).toBe('""')
  expect(ordinary.__TAUKEI_TEST_SYNTHETIC_HOST__).toBe('""')
})
